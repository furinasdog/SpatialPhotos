#include "repair.h"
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
        require(argc == 2, "model directory");
        const std::string folder = argv[1];
        auto graph = load(folder + "/repair.param");
        graph.push_back(0);
        auto weights = load(folder + "/repair.bin");
        constexpr int w = 3001, h = 591;
        Image image{w, h, std::vector<uint8_t>(w * h * 4, 255)};
        auto apply = [&](const std::vector<float>& strokes) {
            inpaintSelection(image, strokes, reinterpret_cast<const char*>(graph.data()),
                             weights.data(), weights.size());
        };
        for (auto invalid : std::vector<std::vector<float>>{{}, {1, 1}, {0, 0, 0, 0, -1},
                 {0, 0, std::numeric_limits<float>::quiet_NaN(), 0, 0.1f}}) {
            try {
                apply(invalid);
                throw std::runtime_error("invalid stroke accepted");
            } catch (const std::invalid_argument&) {}
        }
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const int i = (y * w + x) * 4;
                image.rgba[i] = x % 240;
                image.rgba[i + 1] = y % 180;
                image.rgba[i + 2] = 16;
            }
        const auto before = image.rgba;
        apply({0, 0, 0, 0, 0.05f, 0.45f, 0.5f, 0.55f, 0.5f, 0.01f, 1, 1, 1, 1, 0.055f});
        require(image.width == w && image.height == h, "source size changed");
        int changed[3]{};
        for (int y = 0; y < h; ++y)
            for (int x = 0; x < w; ++x) {
                const int i = (y * w + x) * 4;
                require(image.rgba[i + 3] == 255, "opacity");
                if (std::equal(before.begin() + i, before.begin() + i + 4, image.rgba.begin() + i)) continue;
                if (x < 32 && y < 32) ++changed[0];
                else if (x > w - 35 && y > h - 35) ++changed[1];
                else if (std::abs(y - h / 2) < 8 && std::abs(x - w / 2) < 160) ++changed[2];
                else throw std::runtime_error("unpainted pixel changed");
            }
        for (int n : changed) require(n > 100, "missed stroke");
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
