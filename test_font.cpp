#include <cstdio>
#include <cstdlib>
#include <vector>
#include <fstream>

// Minimal stb_truetype
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

int main() {
    const char* path = "/System/Library/Fonts/AppleSDGothicNeo.ttc";

    std::ifstream f(path, std::ios::binary | std::ios::ate);
    if (!f.is_open()) { printf("Cannot open %s\n", path); return 1; }
    auto sz = f.tellg();
    f.seekg(0);
    std::vector<unsigned char> data((size_t)sz);
    f.read(reinterpret_cast<char*>(data.data()), sz);
    f.close();
    printf("Font file: %s (%zu bytes)\n", path, data.size());

    // Try all font indices in the TTC
    for (int idx = 0; idx < 20; idx++) {
        int offset = stbtt_GetFontOffsetForIndex(data.data(), idx);
        if (offset < 0) break;

        stbtt_fontinfo info;
        if (!stbtt_InitFont(&info, data.data(), offset)) {
            printf("  [%d] offset=%d - InitFont FAILED\n", idx, offset);
            continue;
        }

        // Test: Korean '가' (U+AC00), '한' (U+D55C), ASCII 'A' (U+0041)
        int gA   = stbtt_FindGlyphIndex(&info, 0x0041); // 'A'
        int gGa  = stbtt_FindGlyphIndex(&info, 0xAC00); // '가'
        int gHan = stbtt_FindGlyphIndex(&info, 0xD55C); // '한'
        int gGl  = stbtt_FindGlyphIndex(&info, 0xAE00); // '글'

        printf("  [%d] offset=%d  A=%d  가=%d  한=%d  글=%d\n",
               idx, offset, gA, gGa, gHan, gGl);
    }

    // Also test Menlo
    const char* menlo = "/System/Library/Fonts/Menlo.ttc";
    std::ifstream f2(menlo, std::ios::binary | std::ios::ate);
    if (f2.is_open()) {
        auto sz2 = f2.tellg();
        f2.seekg(0);
        std::vector<unsigned char> data2((size_t)sz2);
        f2.read(reinterpret_cast<char*>(data2.data()), sz2);
        f2.close();

        int offset = stbtt_GetFontOffsetForIndex(data2.data(), 0);
        stbtt_fontinfo info2;
        if (stbtt_InitFont(&info2, data2.data(), offset)) {
            int gA = stbtt_FindGlyphIndex(&info2, 0x0041);
            int gGa = stbtt_FindGlyphIndex(&info2, 0xAC00);
            printf("\nMenlo[0]: A=%d  가=%d\n", gA, gGa);
        }
    }

    return 0;
}
