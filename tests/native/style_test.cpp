#include "style.h"
#include <algorithm>
#include <limits>
#include <cmath>
#include <fstream>
#include <iostream>
#include <iterator>
#include <numeric>
#include <stdexcept>
#include <string>

using namespace spatial;

namespace {
void require(bool pass, const char* why)
{
    if (!pass) throw std::runtime_error(why);
}

std::vector<uint8_t> load(const std::string& file)
{
    std::ifstream stream(file, std::ios::binary | std::ios::ate);
    require(bool(stream), "open");
    std::vector<uint8_t> contents(size_t(stream.tellg()));
    stream.seekg(0);
    stream.read(reinterpret_cast<char*>(contents.data()), contents.size());
    require(bool(stream), "read");
    return contents;
}

}
int main(int argc, char** argv)
{
    try {
        require(argc >= 2, "model directory");
        const std::string folder = argv[1];
        auto graph = load(folder + "/isacg.param");
        graph.push_back(0);
        auto weights = load(folder + "/isacg.bin");
        Image image{512, 512, std::vector<uint8_t>(512 * 512 * 4, 255)};
        for (int y = 0; y < 512; ++y) {
            for (int x = 0; x < 512; ++x) {
                auto* p = &image.rgba[4 * (y * 512 + x)];
                p[0] = uint8_t(x);
                p[1] = uint8_t(y);
                p[2] = uint8_t(((x / 8 + y / 8) % 2) * 220);
            }
        }
        const auto predict = [&]() {
            return acgProbability(image, reinterpret_cast<const char*>(graph.data()), weights.data(), weights.size());
        };
        // Fixed reference from the original FP32 ONNX graph for the same RGB input.
        const double score = predict();
        std::cout << "pattern " << score << '\n';
        require(std::abs(score - 0.01756654) < 0.0001, "class order, preprocessing or converted model");
        for (int i = 2; i < argc; ++i) {
            image.rgba = load(argv[i]);
            std::cout << argv[i] << ' ' << predict() << '\n';
        }
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
