#include <cstdio>
#include <vector>
#include <fstream>
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

int main() {
    const char* path = "/System/Library/Fonts/AppleSDGothicNeo.ttc";
    std::ifstream f(path, std::ios::binary | std::ios::ate);
    auto sz = f.tellg(); f.seekg(0);
    std::vector<unsigned char> data((size_t)sz);
    f.read(reinterpret_cast<char*>(data.data()), sz); f.close();

    stbtt_fontinfo info;
    int offset = stbtt_GetFontOffsetForIndex(data.data(), 0);
    stbtt_InitFont(&info, data.data(), offset);
    float scale = stbtt_ScaleForPixelHeight(&info, 48.0f);
    printf("scale = %f\n", scale);

    // Test baking '가' (U+AC00)
    int codepoints[] = {0x41, 0xAC00, 0xD55C, 0xAE00}; // A, 가, 한, 글
    const char* names[] = {"A", "가", "한", "글"};

    for (int i = 0; i < 4; i++) {
        int cp = codepoints[i];
        int advance, lsb;
        stbtt_GetCodepointHMetrics(&info, cp, &advance, &lsb);

        int x0, y0, x1, y1;
        stbtt_GetCodepointBitmapBox(&info, cp, scale, scale, &x0, &y0, &x1, &y1);
        int gw = x1 - x0, gh = y1 - y0;

        printf("[%s U+%04X] advance=%d lsb=%d  box=(%d,%d)-(%d,%d) size=%dx%d\n",
               names[i], cp, advance, lsb, x0, y0, x1, y1, gw, gh);

        if (gw > 0 && gh > 0) {
            std::vector<unsigned char> bmp((size_t)(gw * gh), 0);
            stbtt_MakeCodepointBitmap(&info, bmp.data(), gw, gh, gw, scale, scale, cp);

            // Check if bitmap has non-zero pixels
            int nonzero = 0;
            for (auto b : bmp) if (b > 0) nonzero++;
            printf("  bitmap: %d non-zero pixels out of %d (%.1f%%)\n",
                   nonzero, gw*gh, 100.0f * nonzero / (gw*gh));
        }
    }
    return 0;
}
