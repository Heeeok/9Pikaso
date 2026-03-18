#pragma once
// bitmapFont.h — Bitmap font rendering using stb_truetype
// Supports ASCII + Korean (Hangul) via dynamic glyph baking.
// Uses AppleSDGothicNeo (Korean system font) with Menlo fallback.

#include <string>
#include <vector>
#include <unordered_map>
#include <fstream>
#include <iostream>
#include <cmath>
#include <cstring>
#include <glad/glad.h>
#include <glm/glm.hpp>

#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"

struct BitmapFont {
    // Atlas texture
    GLuint texAtlas = 0;
    int atlasW = 0, atlasH = 0;

    // Shader program for textured quads
    GLuint progText = 0;

    // Per-glyph metrics (dynamic, keyed by Unicode codepoint)
    struct GlyphInfo {
        float u0, v0, u1, v1;  // UV coords in atlas
        float x0, y0, x1, y1;  // quad offset from baseline (pixels)
        float advance;          // horizontal advance (pixels)
    };
    std::unordered_map<uint32_t, GlyphInfo> glyphCache;

    float pixelHeight = 32.0f;
    float ascent = 0.0f, descent = 0.0f, lineGap = 0.0f;

    // Font data kept alive for dynamic baking
    std::vector<unsigned char> fontData;
    stbtt_fontinfo fontInfo;
    float fontScale = 0.0f;

    // Fallback font (Menlo for Latin if primary lacks glyph)
    std::vector<unsigned char> fallbackData;
    stbtt_fontinfo fallbackInfo;
    float fallbackScale = 0.0f;
    bool hasFallback = false;

    // Atlas packing state (for dynamic glyph addition)
    int penX = 2, penY = 2, rowH = 0;
    std::vector<unsigned char> atlasBitmap;

    bool ready = false;
    mutable bool atlasDirty = false;  // set when new glyphs baked, needs GL re-upload

    // ─── UTF-8 decoder ───
    static uint32_t decodeUTF8(const char*& p, const char* end) {
        if (p >= end) return 0;
        uint32_t c = (unsigned char)*p;
        int extra = 0;
        if      (c < 0x80)   { p++; return c; }
        else if (c < 0xC0)   { p++; return 0xFFFD; } // invalid
        else if (c < 0xE0)   { c &= 0x1F; extra = 1; }
        else if (c < 0xF0)   { c &= 0x0F; extra = 2; }
        else if (c < 0xF8)   { c &= 0x07; extra = 3; }
        else                  { p++; return 0xFFFD; }
        p++;
        for (int i = 0; i < extra && p < end; i++, p++) {
            if (((unsigned char)*p & 0xC0) != 0x80) return 0xFFFD;
            c = (c << 6) | ((unsigned char)*p & 0x3F);
        }
        return c;
    }

    // ─── Load a font file into buffer + init stbtt ───
    static bool loadFont(const char* path,
                         std::vector<unsigned char>& data,
                         stbtt_fontinfo& info,
                         float& scale,
                         float fontSize)
    {
        std::ifstream f(path, std::ios::binary | std::ios::ate);
        if (!f.is_open()) return false;
        auto sz = f.tellg();
        f.seekg(0);
        data.resize((size_t)sz);
        f.read(reinterpret_cast<char*>(data.data()), sz);
        f.close();

        int offset = stbtt_GetFontOffsetForIndex(data.data(), 0);
        if (!stbtt_InitFont(&info, data.data(), offset)) return false;
        scale = stbtt_ScaleForPixelHeight(&info, fontSize);
        return true;
    }

    // ─── Init: load fonts and bake initial ASCII atlas ───
    bool init(const char* fontPath, float fontSize = 36.0f) {
        pixelHeight = fontSize;

        // Primary font (Korean-capable)
        if (!loadFont(fontPath, fontData, fontInfo, fontScale, fontSize)) {
            std::cerr << "[BitmapFont] Cannot load primary: " << fontPath << std::endl;
            return false;
        }

        // Fallback font (Menlo for better Latin rendering)
        hasFallback = loadFont("/System/Library/Fonts/Menlo.ttc",
                               fallbackData, fallbackInfo, fallbackScale, fontSize);

        int iAscent, iDescent, iLineGap;
        stbtt_GetFontVMetrics(&fontInfo, &iAscent, &iDescent, &iLineGap);
        ascent  = (float)iAscent  * fontScale;
        descent = (float)iDescent * fontScale;
        lineGap = (float)iLineGap * fontScale;

        // Initial atlas (2048x2048 for Korean support)
        atlasW = 2048;
        atlasH = 2048;
        atlasBitmap.resize((size_t)(atlasW * atlasH), 0);
        penX = 2; penY = 2; rowH = 0;

        // Pre-bake ASCII 32..126
        for (uint32_t c = 32; c <= 126; c++) {
            bakeGlyph(c);
        }

        // Upload atlas to OpenGL
        glGenTextures(1, &texAtlas);
        glBindTexture(GL_TEXTURE_2D, texAtlas);
        glTexImage2D(GL_TEXTURE_2D, 0, GL_RED, atlasW, atlasH, 0,
                     GL_RED, GL_UNSIGNED_BYTE, atlasBitmap.data());
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
        glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        glBindTexture(GL_TEXTURE_2D, 0);

        buildShader();

        ready = true;

        // Verify Korean support: try baking '가' (U+AC00)
        int testGlyph = stbtt_FindGlyphIndex(&fontInfo, 0xAC00);
        std::cout << "[BitmapFont] Loaded " << fontPath
                  << " (" << pixelHeight << "px, atlas " << atlasW << "x" << atlasH
                  << ", glyphs=" << glyphCache.size()
                  << ", Korean test(가)=" << testGlyph << ")" << std::endl;
        if (testGlyph == 0)
            std::cerr << "[BitmapFont] WARNING: Font has no Korean glyphs!" << std::endl;

        return true;
    }

    // ─── Bake a single glyph into the atlas ───
    bool bakeGlyph(uint32_t codepoint) {
        if (glyphCache.count(codepoint)) return true; // already cached

        // Determine which font has this glyph
        stbtt_fontinfo* useInfo = &fontInfo;
        float useScale = fontScale;

        int glyphIdx = stbtt_FindGlyphIndex(&fontInfo, (int)codepoint);
        if (glyphIdx == 0 && hasFallback) {
            int fbIdx = stbtt_FindGlyphIndex(&fallbackInfo, (int)codepoint);
            if (fbIdx != 0) {
                useInfo = &fallbackInfo;
                useScale = fallbackScale;
                glyphIdx = fbIdx;
            }
        }

        int advance, lsb;
        stbtt_GetCodepointHMetrics(useInfo, (int)codepoint, &advance, &lsb);

        int x0, y0, x1, y1;
        stbtt_GetCodepointBitmapBox(useInfo, (int)codepoint, useScale, useScale, &x0, &y0, &x1, &y1);

        int gw = x1 - x0;
        int gh = y1 - y0;

        // Handle whitespace / zero-size glyphs
        if (gw <= 0 || gh <= 0) {
            GlyphInfo gi{};
            gi.advance = (float)advance * useScale;
            glyphCache[codepoint] = gi;
            return true;
        }

        // Wrap to next row if needed
        if (penX + gw + 2 >= atlasW) {
            penX = 2;
            penY += rowH + 2;
            rowH = 0;
        }
        if (penY + gh + 2 >= atlasH) {
            // Atlas full — can't add more
            std::cerr << "[BitmapFont] Atlas full, can't bake U+" << std::hex << codepoint << std::dec << std::endl;
            return false;
        }

        // Render glyph bitmap
        stbtt_MakeCodepointBitmap(useInfo,
                                  &atlasBitmap[(size_t)(penY * atlasW + penX)],
                                  gw, gh, atlasW, useScale, useScale, (int)codepoint);

        GlyphInfo gi;
        gi.u0 = (float)penX / (float)atlasW;
        gi.v0 = (float)penY / (float)atlasH;
        gi.u1 = (float)(penX + gw) / (float)atlasW;
        gi.v1 = (float)(penY + gh) / (float)atlasH;
        gi.x0 = (float)x0;
        gi.y0 = (float)y0;
        gi.x1 = (float)x1;
        gi.y1 = (float)y1;
        gi.advance = (float)advance * useScale;

        glyphCache[codepoint] = gi;

        penX += gw + 2;
        if (gh + 2 > rowH) rowH = gh + 2;

        return true;
    }

    // ─── Re-upload atlas texture after dynamic baking ───
    void uploadAtlas() {
        if (!texAtlas) return;
        glBindTexture(GL_TEXTURE_2D, texAtlas);
        glTexSubImage2D(GL_TEXTURE_2D, 0, 0, 0, atlasW, atlasH,
                        GL_RED, GL_UNSIGNED_BYTE, atlasBitmap.data());
        glBindTexture(GL_TEXTURE_2D, 0);
    }

    // ─── Ensure all glyphs in a string are baked ───
    void ensureGlyphs(const std::string& text) {
        const char* p = text.c_str();
        const char* end = p + text.size();
        while (p < end) {
            uint32_t cp = decodeUTF8(p, end);
            if (cp == 0 || cp == 0xFFFD) continue;
            if (!glyphCache.count(cp)) {
                if (bakeGlyph(cp)) atlasDirty = true;
            }
        }
    }

    // ─── Flush atlas to GPU if dirty (call once per frame before drawing) ───
    void flushAtlas() {
        if (atlasDirty && texAtlas) {
            std::cout << "[BitmapFont] flushAtlas: uploading " << glyphCache.size() << " glyphs" << std::endl;
            uploadAtlas();
            atlasDirty = false;
        }
    }

    // ─── Build shader for textured quads ───
    void buildShader() {
        const char* vs = R"(
            #version 330 core
            layout(location=0) in vec3 aPos;
            layout(location=1) in vec2 aUV;
            layout(location=2) in vec4 aColor;
            uniform mat4 uMVP;
            out vec2 vUV;
            out vec4 vColor;
            void main(){
                gl_Position = uMVP * vec4(aPos, 1.0);
                vUV = aUV;
                vColor = aColor;
            }
        )";
        const char* fs = R"(
            #version 330 core
            in vec2 vUV;
            in vec4 vColor;
            uniform sampler2D uAtlas;
            out vec4 FragColor;
            void main(){
                float a = texture(uAtlas, vUV).r;
                if(a < 0.02) discard;
                FragColor = vec4(vColor.rgb, vColor.a * a);
            }
        )";

        auto compile = [](GLenum type, const char* src) -> GLuint {
            GLuint s = glCreateShader(type);
            glShaderSource(s, 1, &src, nullptr);
            glCompileShader(s);
            int ok; glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
            if (!ok) {
                char log[512];
                glGetShaderInfoLog(s, 512, nullptr, log);
                std::cerr << "[BitmapFont] Shader error: " << log << std::endl;
            }
            return s;
        };

        GLuint vsh = compile(GL_VERTEX_SHADER, vs);
        GLuint fsh = compile(GL_FRAGMENT_SHADER, fs);
        progText = glCreateProgram();
        glAttachShader(progText, vsh);
        glAttachShader(progText, fsh);
        glLinkProgram(progText);
        glDeleteShader(vsh);
        glDeleteShader(fsh);
    }

    // ─── Get glyph (with on-demand baking) ───
    const GlyphInfo& getGlyph(uint32_t cp) {
        auto it = glyphCache.find(cp);
        if (it != glyphCache.end()) return it->second;
        // Fallback: try to bake, or return '?'
        if (bakeGlyph(cp)) {
            uploadAtlas();
            return glyphCache[cp];
        }
        return glyphCache.count('?') ? glyphCache['?'] : glyphCache[' '];
    }

    // ─── Measure text width in world units (UTF-8 aware) ───
    float measureWidth(const std::string& text, float worldScale) const {
        float px = 0.0f;
        const char* p = text.c_str();
        const char* end = p + text.size();
        while (p < end) {
            uint32_t cp = decodeUTF8(p, end);
            if (cp == 0) break;
            auto it = glyphCache.find(cp);
            if (it != glyphCache.end()) {
                px += it->second.advance;
            } else {
                // Glyph not cached yet; use '?' width
                auto qit = glyphCache.find('?');
                if (qit != glyphCache.end()) px += qit->second.advance;
            }
        }
        return px * worldScale / pixelHeight;
    }

    // ─── Append billboarded text quads (UTF-8 aware) ───
    // Vertex format: pos.xyz(3) + uv.xy(2) + color.rgba(4) = 9 floats per vertex
    // 6 vertices per glyph (2 triangles)
    // Auto-bakes missing glyphs on demand (call flushAtlas() before GL draw)
    void appendText(std::vector<float>& verts,
                    const std::string& text,
                    const glm::vec3& anchor,
                    const glm::vec3& camRight,
                    const glm::vec3& camUp,
                    float worldScale,
                    float r, float g, float b, float a)
    {
        if (!ready || text.empty()) return;

        // Auto-ensure all glyphs are baked
        ensureGlyphs(text);

        float invPH = worldScale / pixelHeight;

        // Center the text horizontally
        float totalW = 0.0f;
        {
            const char* p = text.c_str();
            const char* end = p + text.size();
            while (p < end) {
                uint32_t cp = decodeUTF8(p, end);
                if (cp == 0) break;
                auto it = glyphCache.find(cp);
                if (it != glyphCache.end()) totalW += it->second.advance;
            }
        }
        float penXLocal = -totalW * 0.5f;

        const char* p = text.c_str();
        const char* end = p + text.size();
        while (p < end) {
            uint32_t cp = decodeUTF8(p, end);
            if (cp == 0) break;

            auto it = glyphCache.find(cp);
            if (it == glyphCache.end()) {
                auto qit = glyphCache.find('?');
                if (qit != glyphCache.end()) penXLocal += qit->second.advance;
                continue;
            }
            const GlyphInfo& gl = it->second;

            float gw = gl.x1 - gl.x0;
            float gh = gl.y1 - gl.y0;
            if (gw < 0.5f || gh < 0.5f) {
                penXLocal += gl.advance;
                continue;
            }

            float qx0 = penXLocal + gl.x0;
            float qy0 = -(gl.y0);
            float qx1 = penXLocal + gl.x1;
            float qy1 = -(gl.y1);

            glm::vec3 p00 = anchor + camRight * (qx0 * invPH) + camUp * (qy0 * invPH);
            glm::vec3 p10 = anchor + camRight * (qx1 * invPH) + camUp * (qy0 * invPH);
            glm::vec3 p01 = anchor + camRight * (qx0 * invPH) + camUp * (qy1 * invPH);
            glm::vec3 p11 = anchor + camRight * (qx1 * invPH) + camUp * (qy1 * invPH);

            auto push = [&](const glm::vec3& pt, float u, float v) {
                verts.insert(verts.end(), {pt.x, pt.y, pt.z, u, v, r, g, b, a});
            };

            push(p00, gl.u0, gl.v0);
            push(p10, gl.u1, gl.v0);
            push(p11, gl.u1, gl.v1);

            push(p00, gl.u0, gl.v0);
            push(p11, gl.u1, gl.v1);
            push(p01, gl.u0, gl.v1);

            penXLocal += gl.advance;
        }
    }

    // ─── Cleanup ───
    void destroy() {
        if (texAtlas) { glDeleteTextures(1, &texAtlas); texAtlas = 0; }
        if (progText) { glDeleteProgram(progText); progText = 0; }
        glyphCache.clear();
        fontData.clear();
        fallbackData.clear();
        atlasBitmap.clear();
        ready = false;
    }
};
