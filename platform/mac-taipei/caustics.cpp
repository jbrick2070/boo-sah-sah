#include "caustics.h"
#include "siren_weights.hpp"

#include <array>
#include <bit>
#include <cmath>

static_assert(TaipeiSirenLayers == boo::siren::kLayers);
static_assert(TaipeiSirenHalfWords == 2 * boo::siren::kLayers * boo::siren::kWordsPerLayer);

void taipeiSirenWeights(uint16_t* dense)
{
    const auto words = boo::siren::buildDeterministicTensorWeights();
    for (uint32_t layer = 0; layer < boo::siren::kLayers; ++layer) {
        auto* expansion = dense + layer * 1024u;
        auto* projection = expansion + 512u;
        for (uint32_t matrix = 0; matrix < 8u; ++matrix) {
            // An original m16n8k16 B fragment packs four values per lane. Unpack into K-by-N row-major weights.
            for (uint32_t lane = 0; lane < 32u; ++lane) {
                const uint32_t offset = layer * boo::siren::kWordsPerLayer + matrix * 64u + lane * 2u;
                for (uint32_t element = 0; element < 4u; ++element) {
                    const auto value = static_cast<uint16_t>(words[offset + element / 2u] >> (16u * (element % 2u)));
                    const uint32_t row = 2u * (lane % 4u) + element % 2u + 8u * (element / 2u);
                    const uint32_t column = lane / 4u;
                    if (matrix < 4u) {
                        expansion[row * 32u + matrix * 8u + column] = value;
                    } else {
                        const uint32_t block = matrix - 4u;
                        projection[(row + 16u * (block % 2u)) * 16u + 8u * (block / 2u) + column] = value;
                    }
                }
            }
        }
    }
}

void taipeiSirenReference(const uint16_t* dense, uint32_t x, uint32_t y,
                          float seconds, float reveal, float phaseShift, float* rgba)
{
    std::array<float, 16> state{};
    std::array<_Float16, 32> activation{};
    const float u = std::fma(static_cast<float>(x), 2.0f / 320.0f, -1.0f);
    const float v = std::fma(static_cast<float>(y), 2.0f / 180.0f, -1.0f);
    for (uint32_t i = 0; i < 4u; ++i) {
        const float frequency = static_cast<float>(i + 1u) * 2.7182817f;
        const float phaseX = std::fma(u, frequency, std::fma(seconds, 0.65f, phaseShift));
        const float phaseY = std::fma(v, frequency, reveal);
        state[i * 2u] = std::sin(phaseX);
        state[i * 2u + 1u] = std::cos(phaseY);
        state[i * 2u + 8u] = std::sin(phaseX + phaseY);
        state[i * 2u + 9u] = std::cos(phaseX - phaseY);
    }
    for (uint32_t layer = 0; layer < boo::siren::kLayers; ++layer) {
        const auto* weights = dense + layer * 1024u;
        for (uint32_t out = 0; out < activation.size(); ++out) {
            float sum = 0.0f;
            for (uint32_t in = 0; in < state.size(); ++in) {
                const float weight = std::bit_cast<_Float16>(weights[in * 32u + out]);
                sum = std::fma(static_cast<_Float16>(state[in]), weight, sum);
            }
            activation[out] = static_cast<_Float16>(std::sin(sum));
        }
        for (uint32_t out = 0; out < state.size(); ++out) {
            for (uint32_t in = 0; in < activation.size(); ++in) {
                const float weight = std::bit_cast<_Float16>(weights[512u + in * 16u + out]);
                state[out] = std::fma(activation[in], weight, state[out]);
            }
        }
    }
    constexpr std::array<uint32_t, 4> channels{0u, 1u, 8u, 9u};
    for (uint32_t channel = 0; channel < channels.size(); ++channel) {
        rgba[channel] = std::fma(std::sin(state[channels[channel]]), 0.5f, 0.5f);
    }
    rgba[3] *= rgba[3];
}
