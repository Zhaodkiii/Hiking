#include "renderer.h"
#include <algorithm>
#include <cassert>
#include <chrono>
#include <cstring>
#include <fstream>
#include <iostream>
#include <string>

using namespace hiker;
Bytes readFile(const std::string &path) {
    std::ifstream file(path, std::ios::binary|std::ios::ate);
    assert(file && file.tellg()>0);
    Bytes data(file.tellg());
    file.seekg(0);
    file.read(reinterpret_cast<char*>(data.data()),data.size());
    return data;
}

int main(int argc, char **argv) {
    assert(argc==5);
    auto model=readFile(argv[1]);
    std::vector<double> elapsed;
    for(int i=0;i<std::stoi(argv[4]);i++) {
        auto packet=readFile(std::string(argv[2])+"/pose-"+std::to_string(i));
        std::vector<float> pose(packet.size()/4);
        std::memcpy(pose.data(),packet.data(),packet.size());
        bool portrait=pose[19]>0;
        int w=portrait ? 224 : 537, h=portrait ? 224 : 640;
        Bytes pixels;
        const auto start=std::chrono::steady_clock::now();
        assert(render(model,pose,w,h,pixels));
        double ms=std::chrono::duration<double,std::milli>(std::chrono::steady_clock::now()-start).count();
        if (!portrait) elapsed.push_back(ms);
        int covered=0;
        for(size_t j=3;j<pixels.size();j+=4) covered+=(pixels[j]==255);
        assert(covered>w*h*.08 && covered<w*h*.99);
        std::ofstream file(std::string(argv[3])+"/"+std::to_string(i)+".rgba",std::ios::binary);
        file.write(reinterpret_cast<char*>(pixels.data()),pixels.size());
        assert(!render(model,pose,1048576,h,pixels));
        pose[STRIDE+3]=model.size();
        assert(!render(model,pose,w,h,pixels));
    }
    std::sort(elapsed.begin(),elapsed.end());
    std::cout<<"PASS "<<argv[4]<<" native 3D frames and invalid bounds. Host median at 537x640: "
             <<elapsed[elapsed.size()/2]<<" ms\n";
}
