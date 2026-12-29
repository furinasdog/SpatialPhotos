#include "superres.h"
#include <algorithm>
#include <chrono>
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

Image pattern(int w, int h)
{
    Image sample{w, h, std::vector<uint8_t>(w * h * 4, 255)};
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            auto* p = sample.rgba.data() + 4 * (w * y + x);
            p[0] = uint8_t(132 + (x * 2 + y * 3) % 88);
            p[1] = uint8_t((x * 5 + y * 11) % 139);
            p[2] = uint8_t(9 + (x + 3 * y) % 15);
        }
    }
    return sample;
}

void run(const std::string& root, int scale, const std::string& output)
{
    const std::string base = root + (scale == 4 ? "/anime" : "/real");
    auto param = load(base + ".param");
    const auto data = load(base + ".bin");
    require(param.size() == (scale == 4 ? kAnimeGraph : kRealGraph), "graph size");
    param.push_back(0);
    auto graph = reinterpret_cast<const char*>(param.data());
    Image in = pattern(45, 27);
    int prev = -1;
    auto now = std::chrono::steady_clock::now();
    auto out = enhance(in, scale, graph, data.data(), data.size(), [&](int n) {
        require(n >= 0 && n > prev && n <= 1000, "monotonic progress");
        prev = n;
        return true;
    });
    require(prev == 1000 && out.width == scale * 45 && out.height == scale * 27, "size");
    int difference = 0;
    for (size_t i = 0; i < out.rgba.size(); i += 4) {
        require(out.rgba[i + 3] == 255, "opaque");
        difference += int(out.rgba[i]) - int(out.rgba[i+2]);
    }
    require(difference > 68 * out.width * out.height, "RGB order or scale");
    if (!output.empty()) {
        std::ofstream file(output + std::to_string(scale) + ".rgba", std::ios::binary);
        file.write(reinterpret_cast<char*>(out.rgba.data()), out.rgba.size());
    }
    bool cancelled = false;
    try {
        enhance(pattern(235, 4), scale, graph, data.data(), data.size(), [](int n) { return n == 0; });
    } catch (const std::exception& e) {
        cancelled = std::string(e.what()) == "CANCELLED";
    }
    require(cancelled, "tile cancellation");
    std::cout << "x" << scale << " red - blue " << double(difference) / out.width / out.height
              << ", " << std::chrono::duration<double>(std::chrono::steady_clock::now() - now).count() << " s\n";
}
}

int main(int argc, char** argv)
{
    try {
        require(argc >= 2, "model/sr directory required");
        require(superSize(1400, 801, 4).height == 2343, "aspect");
        require(superSize(1887, 505, 2).width == 3774, "native x2");
        require(superSize(1025, 2000, 4).height == 4096, "capped portrait");
        require(superSize(2900, 450, 2).width == 4096, "capped landscape");
        require(superSize(1208, 680, 4, false).width == 4832, "no cap");
        for (int scale : {4, 2}) run(argv[1], scale, argc > 2 ? argv[2] : "");
        return 0;
    } catch (const std::exception& e) {
        std::cerr << e.what() << '\n';
        return 1;
    }
}
