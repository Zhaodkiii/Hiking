#include "renderer.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>

namespace hiker {
namespace {
struct Vec {
    float x, y, z;
    Vec operator+(Vec b) const { return {x+b.x, y+b.y, z+b.z}; }
    Vec operator*(float k) const { return {x*k, y*k, z*k}; }
    Vec operator*(Vec b) const { return {x*b.x, y*b.y, z*b.z}; }
    Vec unit() const { return *this * (1.f / std::sqrt(std::max(1e-10f, x*x+y*y+z*z))); }
};

template <typename T> T read(const uint8_t *ptr) {
    T t;
    std::memcpy(&t, ptr, sizeof(t));
    return t;
}
static_assert(sizeof(Vec) == 12);

struct Transform {
    Vec origin, scale, inverse, a, b, c;
    explicit Transform(const float *row) {
        origin = {row[6],row[7],row[8]};
        float x=row[9], y=row[10], z=row[11], w=row[12];
        a = {1-2*y*y-2*z*z, 2*(x*y+z*w), 2*(x*z-y*w)};
        b = {2*(x*y-z*w), 1-2*x*x-2*z*z, 2*(y*z+x*w)};
        c = {2*(x*z+y*w), 2*(y*z-x*w), 1-2*x*x-2*y*y};
        scale = {row[13],row[14],row[15]};
        inverse = {1/scale.x,1/scale.y,1/scale.z};
    }
    Vec rotate(Vec v) const { return a*v.x + b*v.y + c*v.z; }
    Vec point(Vec v) const { return rotate(v*scale) + origin; }
    Vec normal(Vec n) const { return rotate(n*inverse); }
};

// Keep lighting in linear space until the final transfer to sRGB. Coefficients
// mirror the directional, rim and fill sources in PlazaScene.swift.
Vec shade(Vec n, Vec rgb, int material, bool portrait) {
    auto dot = [n](Vec light) { return std::max(0.f, n.x*light.x+n.y*light.y+n.z*light.z); };
    const float key = dot({-.46852f,.62470f,.62470f});
    const float rim = dot(portrait ? Vec{.4082f,.8165f,-.4082f} : Vec{.6396f,.4264f,-.6396f});
    const float fill = dot(portrait ? Vec{.5345f,.2673f,.8018f} : Vec{.5494f,.1374f,.8242f});
    const Vec lit = Vec{1,1,1} * (portrait ? .53f+.74f*key+1.15f*rim+.225f*fill
                                           : .515f+.735f*key+1.13f*rim+.225f*fill);
    const float h = dot({-.26f,.347f,.901f});
    float spec = h*h;
    spec *= spec;
    spec *= spec;
    Vec gloss{.008f,.008f,.008f};
    if (material == 1 || material == 6) gloss = {.012f,.005f,.003f}; // skin
    if (material == 2) gloss = {.050f,.021f,.013f}; // hair
    if (material == 3 || material == 5) gloss = {.38f,.38f,.38f};    // lens
    if (material != 1 && material != 6) spec *= spec;
    if (material == 3 || material == 5) { spec *= spec; spec *= spec; }
    const Vec color = rgb*lit + gloss*spec;
    static const auto lut = [] {
        std::array<float,4096> t{};
        for (size_t i=0;i<t.size();++i) t[i]=255.f*std::pow(i/4095.f,1.f/2.2f);
        return t;
    }();
    auto srgb = [](float x) { return lut[static_cast<int>(4095*std::clamp(x,0.f,1.f)+.5f)]; };
    return {srgb(color.x),srgb(color.y),srgb(color.z)};
}

// Match the per-vertex targets of TrailActing.swift before applying joint
// transforms. Lids close over recessed pupils. The boot sole stays planted.
Vec morph(Vec v, int piece, const float *actor) {
    const float x=std::abs(v.x), smile=actor[16], brow=actor[17];
    switch (piece) {
    case 4: case 5: {
        const float blink=actor[1], wink=v.x>0 ? 0.f : actor[2];
        if (blink+wink<=0) break;
        const float dx=(x-.106f)/.056f;
        const float target=1.551f+(v.y-1.554f)*.085f;
        v.y+=(target-v.y)*(blink+wink)+(.013f*wink-.006f*blink)*(1-dx*dx);
        if (piece==5) v.z-=.055f*(blink+wink);
        break;
    }
    case 6: {
        if (v.z<=.14f) break;
        const float dx=(x-.146f)*13, dy=(v.y-1.49f)*19;
        const float amount=std::exp(-dx*dx-dy*dy)*smile;
        v.y+=.011f*amount;
        v.z+=.005f*amount;
        break;
    }
    case 7: {
        const float raise=brow>=0 ? brow*(v.x<0 ? .027f : .009f) : -brow*(-.016f+(x-.106f)*.24f);
        v.y+=raise;
        v.z-=raise*.29f;
        break;
    }
    case 8: {
        const float height=actor[0]>=4 ? 1.436f : 1.46f;
        const float open=.34f+(actor[0]==2 ? 1.2f : .79f)*smile;
        v.x*=.82f+.24f*smile;
        v.y=height+(v.y-height)*open+(-.008f+.017f*smile)*144*x*x-(actor[0]==2 ? .013f : 0.f);
        break;
    }
    case 9: {
        const float u=std::clamp((v.y-.23f)/(.51f+actor[18]),0.f,1.f), knee=4*u*(1-u);
        const float shift=actor[4]-actor[3], bend=actor[5];
        const float loose=(v.x<0 ? actor[4] : actor[3])*.058f+(v.x<0 ? actor[3] : actor[4])*.011f;
        v.x+=v.x*.09f*knee*bend+.126f*shift*u;
        v.y-=.106f*u*bend;
        v.z+=(loose+.136f*bend)*knee-.048f*u*bend;
        break;
    }
    }
    return v;
}

struct Vertex {
    Vec p, color;
};

// Screen-space z-buffer, with two-sided triangles for the double-sided
// SceneKit materials. Render into the transparent image at physical resolution.
void triangle(const Vertex &a, const Vertex &b, const Vertex &c, int w, int h,
              float *z, uint8_t *pixels) {
    const float ax = a.p.x, ay = a.p.y;
    const float bx = b.p.x-ax, by = b.p.y-ay, cx = c.p.x-ax, cy = c.p.y-ay;
    const float area = bx*cy-by*cx;
    if (std::fabs(area) < 1e-4f) return;
    const int x0 = std::max(0, (int)std::ceil(std::min({ax,b.p.x,c.p.x})));
    const int y0 = std::max(0, (int)std::ceil(std::min({ay,b.p.y,c.p.y})));
    const int x1 = std::min(w-1, (int)std::floor(std::max({ax,b.p.x,c.p.x})));
    const int y1 = std::min(h-1, (int)std::floor(std::max({ay,b.p.y,c.p.y})));
    if (x0>x1 || y0>y1) return;
    const float inv = 1/area;
    for (int y=y0;y<=y1;++y) {
        for (int x=x0;x<=x1;++x) {
            const float u = ((x-ax)*cy - (y-ay)*cx)*inv;
            const float v = ((y-ay)*bx - (x-ax)*by)*inv;
            const float t = 1-u-v;
            if (u < -.00001f || v < -.00001f || t < -.00001f) continue;
            const int idx = y*w+x;
            const float depth = t*a.p.z+u*b.p.z+v*c.p.z;
            if (depth <= z[idx]) continue;
            z[idx] = depth;
            Vec color = a.color*t + b.color*u + c.color*v;
            uint8_t *rgba = pixels+idx*4;
            rgba[0] = uint8_t(color.x+.5f);
            rgba[1] = uint8_t(color.y+.5f);
            rgba[2] = uint8_t(color.z+.5f);
            rgba[3] = 255;
        }
    }
}

bool valid(Vec v) { return std::abs(v.x)<100 && std::abs(v.y)<100 && std::abs(v.z)<100; }
}

bool render(const Bytes &model, const std::vector<float> &pose, int width, int height, Bytes &pixels) {
    if (width<16 || height<16 || width>1024 || height>1024 ||
        pose.size()<2*STRIDE || pose.size()%STRIDE || pose.size()>32*STRIDE) return false;
    for (size_t i=0;i<pose.size();i+=STRIDE) {
        const float *p = pose.data()+i;
        for (int j=0;j<6;++j) if (!(p[j]>=0 && p[j]<=16777216)) return false;
        for (int j=6;j<20;++j) if (!(std::abs(p[j])<10)) return false;
        for (int j=13;j<16;++j) if (p[j]<=1e-5f) return false;
    }
    const Transform root(pose.data());
    if (!(pose[18]>=0 && pose[18]<=1)) return false;
    const bool portrait = pose[19] > 0;
    const float tilt = portrait ? .047f : std::atan2(1.04f,8.6f);
    const float sn = std::sin(tilt), cs = std::cos(tilt), scale = height*.5f;
    pixels.assign(width*height*4, 0);
    std::vector<float> z(width*height, -100.f);
    std::vector<Vertex> vertices;
    for (size_t i=STRIDE;i<pose.size();i+=STRIDE) {
        const float *p = pose.data()+i;
        const size_t pos=p[0], norm=p[1], color=p[2], idx=p[3], count=p[4], indices=p[5];
        if (count>32768 || indices>196608 || indices%3 || pos+count*12>model.size() ||
            norm+count*12>model.size() || color+count*16>model.size() || idx+indices*4>model.size()) return false;
        const Transform joint(p);
        const Vec tint{p[16],p[17],p[18]};
        vertices.resize(count);
        for (size_t j=0;j<count;++j) {
            const Vec v = read<Vec>(&model[pos+j*12]);
            const Vec n = read<Vec>(&model[norm+j*12]);
            const Vec c = read<Vec>(&model[color+j*16]);
            if (!valid(v) || !valid(n) || !valid(c)) return false;
            const Vec world = root.point(joint.point(portrait ? v : morph(v,int(p[19]),pose.data())));
            const Vec normal = root.normal(joint.normal(n)).unit();
            const Vec light = shade(normal, c*tint, int(p[19]), portrait);
            // Swift TrailCastStage uses a vertical 16-degree field of view.
            const float depth = cs*world.z+sn*world.y;
            const float focal = portrait ? scale : scale*7.11537f / std::max(.1f,8.66265f-depth);
            const Vec screen{width*.5f+focal*world.x-.5f,
                             height*.5f-focal*(cs*world.y-sn*world.z)-.5f, depth};
            if (!(std::abs(screen.x)<1e6f && std::abs(screen.y)<1e6f)) return false;
            vertices[j] = {screen, light};
        }
        for (size_t j=0;j<indices;j+=3) {
            const auto face = read<std::array<uint32_t,3>>(&model[idx+j*4]);
            if (face[0]>=count || face[1]>=count || face[2]>=count) return false;
            triangle(vertices[face[0]],vertices[face[1]],vertices[face[2]],width,height,z.data(),pixels.data());
        }
    }
    return true;
}
}
