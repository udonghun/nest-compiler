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
#ifndef NESTC_BACKENDS_VTACOMMON_VTAFULLYCONNECTED_H
#define NESTC_BACKENDS_VTACOMMON_VTAFULLYCONNECTED_H

namespace glow {

class BatchMatMulNode;
class Function;
class FullyConnectedNode;
class MatMulNode;

/// VTA has no fully connected instruction, so quantized FullyConnected layers
/// used to run on the CPU. A 1x1 convolution computes the same thing. Replaces
/// \p FC, [S, K] x [K, N], with a 1x1 convolution over [1, 1, S, K]: the rows
/// become the width of one image, so that all of them go into one VTA call.
///
/// Only layers that the convolution can run on VTA are changed: int8, constant
/// weights and bias, K and N in blocks of 16, zero offsets, power-of-2 rescale.
/// The others stay on the CPU. The CPU layer rounds its result, so rounding is
/// folded into the bias here even without -vta-round-requant; results differ
/// from the CPU layer only by one step, on exact negative ties.
/// Disabled by -vta-fc-to-conv=false. \returns true if \p FC was replaced.
bool convertFCToVTAConv(Function *F, FullyConnectedNode &FC);

/// Replaces the int8 \p MM, [S, K] x [K, N], with a FullyConnected node with a
/// zero bias if its right side is a Constant, that is, if it is a layer with
/// weights and not a product of two activations. \returns true if replaced.
bool convertMatMulToFC(Function *F, MatMulNode &MM);

/// The same for the int8 \p BMM, [B, S, K] x [B, K, N], when its right side is
/// a Constant holding the same weights for every batch: the batches become the
/// rows of one [B * S, K] input. This is how a layer over [1, S, K] arrives.
bool convertBatchMatMulToFC(Function *F, BatchMatMulNode &BMM);

/// \returns false if -vta-matmul=false asks for products of two activations to
/// be computed on the CPU.
bool isVTAMatMulEnabled();

} // namespace glow

#endif // NESTC_BACKENDS_VTACOMMON_VTAFULLYCONNECTED_H
