#pragma once
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <stdexcept>
#include <vector>

namespace rm_modloader::steam_overlay {
// A private composition copy: Steam must not modify renderer jobs or reusable strips.
class FrameBuffer {
    std::vector<uint32_t> pixels_;
    int width_=0, height_=0, next_x_=0, next_y_=0, band_height_=0;
    bool valid_=false;
public:
    void clear() noexcept {
        std::vector<uint32_t>().swap(pixels_);
        width_=height_=next_x_=next_y_=band_height_=0;
        valid_=false;
    }
    void begin(int width,int height) {
        valid_=false;
        if (width<=0 || height<=0 || size_t(width)>pixels_.max_size()/size_t(height))
            throw std::length_error("Invalid Steam overlay frame size");
        const auto count=size_t(width)*size_t(height);
        if (pixels_.size()!=count) {
            std::vector<uint32_t> replacement(count);
            pixels_.swap(replacement);
        }
        width_=width; height_=height;
        next_x_=next_y_=band_height_=0;
        valid_=true;
    }
    // Source is its logical top row; signed pitch handles RGSS DIB orientation.
    bool append(int left,int top,int width,int height,const void* source,ptrdiff_t pitch) noexcept {
        if (!valid_) return false;
        if (!source || width<=0 || height<=0 || left!=next_x_ || top!=next_y_ ||
            left<0 || top<0 || left>width_-width || top>height_-height ||
            (pitch>-ptrdiff_t(width)*4 && pitch<ptrdiff_t(width)*4) ||
            (band_height_ && height!=band_height_)) {
            valid_=false;
            return false;
        }
        auto* input=static_cast<const unsigned char*>(source);
        for (int row=0;row<height;++row)
            std::memcpy(pixels_.data()+size_t(top+row)*width_+left,
                        input+ptrdiff_t(row)*pitch,size_t(width)*4);
        band_height_=height;
        next_x_+=width;
        if (next_x_==width_) { next_x_=0; next_y_+=band_height_; band_height_=0; }
        return true;
    }
    bool complete() const noexcept { return valid_ && next_x_==0 && next_y_==height_; }
    uint32_t* data() noexcept { return pixels_.data(); }
};
}
