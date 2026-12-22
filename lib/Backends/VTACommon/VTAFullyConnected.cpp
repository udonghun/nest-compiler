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

bool glow::convertMatMulToFC(Function *F, MatMulNode &MM) {
  TypeRef inTy = MM.getLHS().getType();
  TypeRef weightsTy = MM.getRHS().getType();
  TypeRef outTy = MM.getResult().getType();
  if (!MM.getResult().getNumUsers() ||
      !llvm::isa<Constant>(MM.getRHS().getNode()) ||
      inTy->getElementType() != ElemKind::Int8QTy ||
      weightsTy->getElementType() != ElemKind::Int8QTy ||
      outTy->getElementType() != ElemKind::Int8QTy) {
    return false;
  }
  Constant *bias = F->getParent()->createConstant(
      ElemKind::Int32QTy, {outTy->dims()[1]},
      inTy->getScale() * weightsTy->getScale(), 0,
      MM.getName().str() + "_vta_bias");
  bias->getPayloadMutable().zero();
  auto *FC = F->createFullyConnected(MM.getName(), MM.getLHS(), MM.getRHS(),
                                     bias, outTy, /* axis */ 1);
  MM.getResult().replaceAllUsesOfWith(FC);
  return true;
}
