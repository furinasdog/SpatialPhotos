#include "scene.h"
#include "repair.h"
#include "da3.h"
#include <filesystem>
#include <cmath>

#include <algorithm>
#include <chrono>
#include <fstream>
#include <iostream>
#include <numeric>
#include <stdexcept>
#include <string>
#include <utility>

using namespace spatial;

std::vector<uint8_t> readBytes(const std::string& path)
{
    std::ifstream in(path, std::ios::binary | std::ios::ate);
    if (!in) throw std::runtime_error("Cannot open " + path);
    auto length = in.tellg();
    std::vector<uint8_t> bytes(static_cast<size_t>(length));
    in.seekg(0);
    if (!in.read(reinterpret_cast<char*>(bytes.data()), length)) throw std::runtime_error("read");
    return bytes;
}

void writeBytes(const std::string& path, const std::vector<uint8_t>& bytes)
{
    std::ofstream out(path, std::ios::binary);
    if (!out.write(reinterpret_cast<const char*>(bytes.data()), bytes.size())) throw std::runtime_error("write");
}

int main(int argc, char** argv)
{
    if (argc != 7 && argc != 8) {
        std::cerr << "depth_test graph.param model.bin image.rgba width height output-prefix [--movie|--high|--probe]\n";
        return 2;
    }
    auto graph = readBytes(argv[1]);
    graph.push_back(0);
    const auto weights = readBytes(argv[2]);
    const int w = std::stoi(argv[4]), h = std::stoi(argv[5]);
    const std::string prefix(argv[6]);
    Image image{w, h, readBytes(argv[3])};
    const auto start = std::chrono::steady_clock::now();
    Depth depth;
    if (argc == 8 && (std::string(argv[7]) == "--high" || std::string(argv[7]) == "--probe")) {
        const auto assets = std::filesystem::path(argv[1]).parent_path().parent_path();
        StageProbe probe;
        std::string previous;
        std::ofstream trace;
        if (std::string(argv[7]) == "--probe") {
            probe = [&](const std::string& name, const float* data, size_t count) {
                if (previous != name) {
                    if (trace.is_open()) trace.close();
                    trace.open(prefix + "-" + name + ".f32", std::ios::binary);
                    previous = name;
                }
                if (!trace.write(reinterpret_cast<const char*>(data), count * sizeof(float)))
                    throw std::runtime_error("probe");
            };
        }
        depth = estimateBase(image, [&](const std::string& path, size_t expected) {
            auto buffer = readBytes((assets / path).string());
            if (buffer.size() != expected) throw std::runtime_error("model size");
            return buffer;
        }, probe);
        const auto cut = occlusionMask(image, depth);
        std::cout << "Foreground cut: " << cut.cutoff << " ";
        if (!cut.mask.empty()) {
            const auto model = std::filesystem::path(argv[1]).parent_path();
            auto repair = readBytes((model / "repair.param").string());
            if (repair.size() != kRepairGraph) throw std::runtime_error("repair param size");
            repair.push_back(0);
            auto data = readBytes((model / "repair.bin").string());
            restoreHidden(image, cut, depth, reinterpret_cast<char*>(repair.data()), data.data(), data.size());
            if (depth.size() != kRepairBytes) throw std::runtime_error("repair length");
            writeBytes(prefix + "-repair.rgba", {depth.begin() + kRepairOffset, depth.end()});
        }
    } else {
        depth = estimate(image, reinterpret_cast<char*>(graph.data()), weights.data(), weights.size());
    }
    if (!validDepth(depth)) throw std::runtime_error("invalid depth");
    const auto mid = std::chrono::steady_clock::now();
    writeBytes(prefix + ".depth", depth);
    std::vector<Plane> planes;
    size_t totalBytes = 0;
    split(image, depth, [&](Plane&& p) { totalBytes += p.pixels.size(); planes.push_back(std::move(p)); });
    const auto end = std::chrono::steady_clock::now();
    std::cout << prefix << ": inference " << std::chrono::duration<double>(mid - start).count()
              << "s, layers " << planes.size() << ", preparation " << std::chrono::duration<double>(end - mid).count()
              << "s, bytes " << totalBytes << ", mean depth "
              << std::accumulate(depth.begin(), depth.begin() + kDepthBytes, 0.0) / kDepthBytes << std::endl;
    std::vector<uint8_t> rgba;
    for (int i = -1; i <= 1; ++i) {
        composite(planes, w, h, {float(i), 0, 0.75f}, rgba);
        writeBytes(prefix + std::to_string(i) + ".rgba", rgba);
    }
    if (argc == 8 && std::string(argv[7]) == "--movie") {
        std::ofstream movie(prefix + ".raw", std::ios::binary);
        for (int i = 0; i < 96; ++i) {
            composite(planes, w, h, orbit(i, 96, 0.75f), rgba);
            movie.write(reinterpret_cast<const char*>(rgba.data()), rgba.size());
        }
        if (!movie) throw std::runtime_error("movie");
    }
}
