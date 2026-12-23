/**
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
#include "VTAFullyConnected.h"
#include "VTARequantRounding.h"

#include "glow/Graph/Graph.h"
#include "glow/Graph/Nodes.h"

#include "llvm/Support/CommandLine.h"

using namespace glow;

// Defined once here for both the VTA and VTAInterpreter backends, see
// VTARequantRounding.cpp.
static llvm::cl::opt<bool> vtaFCToConvOpt(
    "vta-fc-to-conv",
    llvm::cl::desc("Run int8 FullyConnected layers on VTA as 1x1 "
                   "convolutions when their shapes and scales allow it"),
    llvm::cl::init(true));

static llvm::cl::opt<bool> vtaMatMulOpt(
    "vta-matmul",
    llvm::cl::desc("Run int8 MatMul of two activations, as in attention, on "
                   "VTA when the scales allow it"),
    llvm::cl::init(true));

bool glow::isVTAMatMulEnabled() { return vtaMatMulOpt; }

bool glow::convertFCToVTAConv(Function *F, FullyConnectedNode &FC) {
  if (!vtaFCToConvOpt || !FC.getResult().getNumUsers()) {
    return false;
  }
  TypeRef inTy = FC.getInput().getType();
  TypeRef weightsTy = FC.getWeights().getType();
  TypeRef outTy = FC.getResult().getType();
  auto *weights = llvm::dyn_cast<Constant>(FC.getWeights().getNode());
  auto *bias = llvm::dyn_cast<Constant>(FC.getBias().getNode());
  if (!weights || !bias || inTy->dims().size() != 2 ||
      outTy->dims().size() != 2) {
    return false;
  }
  const dim_t S = inTy->dims()[0];
  const dim_t K = weightsTy->dims()[0];
  const dim_t N = weightsTy->dims()[1];
  if (K % 16 != 0 || N % 16 != 0) {
    return false;
  }
  const int shift =
      getVTARequantShift(inTy, weightsTy, FC.getBias().getType(), outTy);
  if (shift < 0) {
    return false;
  }

  Module *M = F->getParent();
  const std::string name = FC.getName().str();

  // Weights [K, N] -> filter [N, 1, 1, K].
  Constant *filter = M->createConstant(
      M->uniqueTypeWithNewShape(weightsTy, {N, 1, 1, K}), name + "_vta_filter");
  auto WH = weights->getPayload().getHandle<int8_t>();
  auto FH = filter->getPayloadMutable().getHandle<int8_t>();
  for (dim_t k = 0; k < K; k++) {
    for (dim_t n = 0; n < N; n++) {
      FH.raw(n * K + k) = WH.raw(k * N + n);
    }
  }

  auto *in = F->createReshape(name + "_vta_in", FC.getInput(), {1, 1, S, K});
  auto *conv = F->createConv(
      name, in, filter, bias, M->uniqueTypeWithNewShape(outTy, {1, 1, S, N}),
      /* kernels */ {1, 1}, /* strides */ {1, 1}, /* pads */ {0, 0, 0, 0},
      /* group */ 1);
  // With -vta-round-requant, foldVTARequantRounding does this for every
  // convolution, including this one.
  if (!isVTARoundRequantEnabled()) {
    addVTARoundingToBias(F, *conv, shift);
  }
  auto *out = F->createReshape(name + "_vta_out", conv, {S, N});
  FC.getResult().replaceAllUsesOfWith(out);
  return true;
}

/// \returns a FullyConnected of \p in and the int8 \p weights without a bias.
static Node *createFCWithoutBias(Function *F, const std::string &name,
                                 NodeValue in, Constant *weights,
                                 TypeRef outTy) {
  Constant *bias = F->getParent()->createConstant(
      ElemKind::Int32QTy, {outTy->dims()[1]},
      in.getType()->getScale() * weights->getType()->getScale(), 0,
      name + "_vta_bias");
  bias->getPayloadMutable().zero();
  return F->createFullyConnected(name, in, weights, bias, outTy, /* axis */ 1);
}

static bool isInt8(TypeRef a, TypeRef b, TypeRef c) {
  return a->getElementType() == ElemKind::Int8QTy &&
         b->getElementType() == ElemKind::Int8QTy &&
         c->getElementType() == ElemKind::Int8QTy;
}

bool glow::convertMatMulToFC(Function *F, MatMulNode &MM) {
  TypeRef outTy = MM.getResult().getType();
  auto *weights = llvm::dyn_cast<Constant>(MM.getRHS().getNode());
  if (!weights || !MM.getResult().getNumUsers() ||
      !isInt8(MM.getLHS().getType(), weights->getType(), outTy)) {
    return false;
  }
  MM.getResult().replaceAllUsesOfWith(createFCWithoutBias(
      F, MM.getName().str(), MM.getLHS(), weights, outTy));
  return true;
}

bool glow::convertBatchMatMulToFC(Function *F, BatchMatMulNode &BMM) {
  TypeRef inTy = BMM.getLHS().getType();
  TypeRef outTy = BMM.getResult().getType();
  auto *batched = llvm::dyn_cast<Constant>(BMM.getRHS().getNode());
  if (!batched || !BMM.getResult().getNumUsers() ||
      !isInt8(inTy, batched->getType(), outTy)) {
    return false;
  }
  const dim_t B = inTy->dims()[0], S = inTy->dims()[1], K = inTy->dims()[2];
  const dim_t N = outTy->dims()[2];
  auto src = batched->getPayload().getHandle<int8_t>();
  for (dim_t i = K * N, e = src.size(); i < e; i++) {
    if (src.raw(i) != src.raw(i - K * N)) {
      return false;
    }
  }

  Module *M = F->getParent();
  const std::string name = BMM.getName().str();
  Constant *weights =
      M->createConstant(M->uniqueTypeWithNewShape(batched->getType(), {K, N}),
                        name + "_vta_weights");
  auto dst = weights->getPayloadMutable().getHandle<int8_t>();
  for (dim_t i = 0; i < K * N; i++) {
    dst.raw(i) = src.raw(i);
  }
  auto *in = F->createReshape(name + "_vta_rows", BMM.getLHS(), {B * S, K});
  auto *FC = createFCWithoutBias(F, name, in, weights,
                                 M->uniqueTypeWithNewShape(outTy, {B * S, N}));
  BMM.getResult().replaceAllUsesOfWith(
      F->createReshape(name + "_vta_batches", FC, {B, S, N}));
  return true;
}
