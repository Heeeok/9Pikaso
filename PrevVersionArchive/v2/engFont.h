#pragma once
#include <vector>
#include <unordered_map>
#include <glm/glm.hpp>

// If a shared Seg2 is not provided, define it here.
// Define ENG_FONT_USE_EXTERNAL_SEG2 before including this header to use an external definition.
#ifndef ENG_FONT_USE_EXTERNAL_SEG2
struct Seg2 { glm::vec2 a, b; };
#endif

static inline void addSeg_eng(std::vector<Seg2>& out, float x1, float y1, float x2, float y2){
    out.push_back({glm::vec2(x1,y1), glm::vec2(x2,y2)});
}

// Very small vector font in a 1x1 box per glyph. Baseline at y=0, cap at y=1.
static void glyphSegments(char c, std::vector<Seg2>& segs){
    segs.clear();

    auto H = [&](float x1,float x2,float y){ addSeg_eng(segs, x1,y, x2,y); };
    auto V = [&](float x,float y1,float y2){ addSeg_eng(segs, x,y1, x,y2); };

    switch(c){
        case 'A':
            H(0.22f,0.78f,0.88f);
            H(0.26f,0.74f,0.50f);
            V(0.18f,0.12f,0.88f);
            V(0.82f,0.12f,0.88f);
            break;

        case 'B':
            V(0.14f,0.12f,0.88f);
            H(0.14f,0.72f,0.88f);
            H(0.14f,0.72f,0.50f);
            H(0.14f,0.72f,0.12f);
            V(0.82f,0.54f,0.86f);
            V(0.82f,0.16f,0.46f);
            break;

        case 'C':
            H(0.22f,0.82f,0.88f);
            H(0.22f,0.82f,0.12f);
            V(0.14f,0.18f,0.82f);
            break;

        case 'D':
            V(0.14f, 0.12f, 0.88f);
            H(0.14f,0.70f,0.12f);
            H(0.14f,0.70f,0.88f);
            V(0.82f, 0.22f, 0.78f);
            break;

        case 'E':
            V(0.14f, 0.12f, 0.88f);
            H(0.14f,0.86f,0.12f);
            H(0.14f,0.74f,0.50f);
            H(0.14f,0.86f,0.88f);
            break;

        case 'F':
            V(0.14f,0.12f,0.88f);
            H(0.14f,0.86f,0.88f);
            H(0.14f,0.74f,0.50f);
            break;

        case 'G':
            H(0.22f,0.82f,0.88f);
            H(0.22f,0.82f,0.12f);
            V(0.14f,0.18f,0.82f);
            V(0.88f,0.12f,0.50f);
            H(0.50f,0.88f,0.50f);
            break;

        case 'H':
            V(0.14f,0.12f,0.88f);
            V(0.86f,0.12f,0.88f);
            H(0.14f,0.86f,0.50f);
            break;

        case 'I':
            H(0.22f,0.82f,0.88f);
            H(0.22f,0.82f,0.12f);
            V(0.52f,0.12f,0.88f);
            break;

        case 'J':
            H(0.22f,0.82f,0.88f);
            V(0.82f,0.22f,0.88f);
            H(0.22f,0.82f,0.12f);
            V(0.22f,0.12f,0.34f);
            break;

        case 'K':
            V(0.14f,0.12f,0.88f);
            addSeg_eng(segs, 0.86f,0.88f, 0.22f,0.50f);
            addSeg_eng(segs, 0.86f,0.12f, 0.22f,0.50f);
            break;

        case 'L':
            V(0.14f,0.12f,0.88f);
            H(0.14f,0.86f,0.12f);
            break;

        case 'M':
            V(0.12f, 0.10f, 0.90f);
            V(0.88f, 0.10f, 0.90f);
            addSeg_eng(segs, 0.12f,0.90f, 0.50f,0.40f);
            addSeg_eng(segs, 0.88f,0.90f, 0.50f,0.40f);
            break;

        case 'N':
            V(0.12f, 0.10f, 0.90f);
            V(0.88f, 0.10f, 0.90f);
            addSeg_eng(segs, 0.12f,0.90f, 0.88f,0.10f);
            break;

        case 'O':
            H(0.22f,0.78f,0.12f);
            H(0.22f,0.78f,0.88f);
            V(0.12f,0.22f,0.78f);
            V(0.88f,0.22f,0.78f);
            break;

        case 'P':
            V(0.14f,0.12f,0.88f);
            H(0.14f,0.78f,0.88f);
            H(0.14f,0.78f,0.50f);
            V(0.88f,0.54f,0.86f);
            break;

        case 'Q':
            H(0.22f,0.78f,0.12f);
            H(0.22f,0.78f,0.88f);
            V(0.12f,0.22f,0.78f);
            V(0.88f,0.22f,0.78f);
            addSeg_eng(segs, 0.62f,0.34f, 0.88f,0.10f);
            break;

        case 'R':
            V(0.14f,0.12f,0.88f);
            H(0.14f,0.74f,0.88f);
            H(0.14f,0.72f,0.50f);
            V(0.82f,0.54f,0.86f);
            addSeg_eng(segs, 0.72f,0.50f, 0.88f,0.12f);
            break;

        case 'S':
            H(0.22f,0.82f,0.88f);
            H(0.22f,0.82f,0.50f);
            H(0.22f,0.82f,0.12f);
            V(0.22f,0.50f,0.88f);
            V(0.82f,0.12f,0.50f);
            break;

        case 'T':
            H(0.18f,0.82f,0.88f);
            V(0.50f,0.12f,0.88f);
            break;

        case 'U':
            V(0.14f,0.22f,0.88f);
            V(0.86f,0.22f,0.88f);
            H(0.22f,0.78f,0.12f);
            break;

        case 'V':
            addSeg_eng(segs, 0.14f,0.88f, 0.50f,0.12f);
            addSeg_eng(segs, 0.86f,0.88f, 0.50f,0.12f);
            break;

        case 'W':
            V(0.14f,0.12f,0.88f);
            V(0.86f,0.12f,0.88f);
            addSeg_eng(segs, 0.14f,0.12f, 0.50f,0.50f);
            addSeg_eng(segs, 0.86f,0.12f, 0.50f,0.50f);
            break;

        case 'X':
            addSeg_eng(segs, 0.14f,0.88f, 0.86f,0.12f);
            addSeg_eng(segs, 0.86f,0.88f, 0.14f,0.12f);
            break;

        case 'Y':
            addSeg_eng(segs, 0.14f,0.88f, 0.50f,0.50f);
            addSeg_eng(segs, 0.86f,0.88f, 0.50f,0.50f);
            V(0.50f,0.12f,0.50f);
            break;

        case 'Z':
            H(0.18f,0.86f,0.88f);
            H(0.18f,0.86f,0.12f);
            addSeg_eng(segs, 0.86f,0.88f, 0.18f,0.12f);
            break;

        // Digits
        case '0':
            H(0.24f,0.78f,0.12f);
            H(0.24f,0.78f,0.88f);
            V(0.20f,0.18f,0.82f);
            V(0.82f,0.18f,0.82f);
            break;
        case '1':
            V(0.52f,0.12f,0.88f);
            H(0.38f,0.52f,0.78f);
            H(0.34f,0.70f,0.12f);
            break;
        case '2':
            // 2: top, upper-right, middle, lower-left, bottom (no diagonal)
            H(0.22f,0.82f,0.88f);
            V(0.82f,0.56f,0.88f);
            H(0.22f,0.82f,0.50f);
            V(0.22f,0.12f,0.50f);
            H(0.22f,0.82f,0.12f);
            break;
        case '3':
            H(0.22f,0.80f,0.88f);
            H(0.30f,0.80f,0.50f);
            H(0.22f,0.80f,0.12f);
            V(0.82f,0.16f,0.84f);
            break;
        case '4':
            V(0.76f,0.12f,0.88f);
            H(0.22f,0.78f,0.52f);
            V(0.28f,0.52f,0.88f);
            break;
        case '5':
            H(0.22f,0.82f,0.88f);
            H(0.22f,0.74f,0.50f);
            H(0.22f,0.82f,0.12f);
            V(0.22f,0.50f,0.88f);
            V(0.82f,0.12f,0.50f);
            break;
        case '6':
            H(0.26f,0.78f,0.88f);
            H(0.26f,0.78f,0.12f);
            H(0.26f,0.76f,0.50f);
            V(0.22f,0.16f,0.84f);
            V(0.82f,0.12f,0.50f);
            break;
        case '7':
            H(0.22f,0.82f,0.88f);
            addSeg_eng(segs, 0.82f,0.88f, 0.30f,0.12f);
            break;
        case '8':
            H(0.26f,0.76f,0.88f);
            H(0.26f,0.76f,0.50f);
            H(0.26f,0.76f,0.12f);
            V(0.22f,0.16f,0.84f);
            V(0.82f,0.16f,0.84f);
            break;
        case '9':
            H(0.26f,0.78f,0.88f);
            H(0.26f,0.78f,0.50f);
            H(0.26f,0.78f,0.12f);
            V(0.22f,0.50f,0.84f);
            V(0.82f,0.16f,0.88f);
            break;

        // Punctuation / symbols
        case '.':
            H(0.48f,0.56f,0.12f);
            V(0.52f,0.12f,0.20f);
            break;
        case ',':
            H(0.48f,0.56f,0.12f);
            addSeg_eng(segs, 0.56f,0.12f, 0.48f,0.02f);
            break;
        case ':':
            H(0.48f,0.56f,0.68f);
            V(0.52f,0.68f,0.76f);
            H(0.48f,0.56f,0.12f);
            V(0.52f,0.12f,0.20f);
            break;
        case ';':
            H(0.48f,0.56f,0.68f);
            V(0.52f,0.68f,0.76f);
            H(0.48f,0.56f,0.12f);
            addSeg_eng(segs, 0.56f,0.12f, 0.48f,0.02f);
            break;
        case '-':
            H(0.26f,0.78f,0.50f);
            break;
        case '_':
            H(0.18f,0.86f,0.10f);
            break;
        case '+':
            H(0.26f,0.78f,0.50f);
            V(0.52f,0.22f,0.78f);
            break;
        case '=':
            H(0.26f,0.78f,0.60f);
            H(0.26f,0.78f,0.40f);
            break;
        case '/':
            addSeg_eng(segs, 0.82f,0.88f, 0.22f,0.12f);
            break;
        case '\\':
            addSeg_eng(segs, 0.22f,0.88f, 0.82f,0.12f);
            break;
        case '(': 
            addSeg_eng(segs, 0.60f,0.88f, 0.36f,0.70f);
            addSeg_eng(segs, 0.36f,0.70f, 0.36f,0.30f);
            addSeg_eng(segs, 0.36f,0.30f, 0.60f,0.12f);
            break;
        case ')':
            addSeg_eng(segs, 0.40f,0.88f, 0.64f,0.70f);
            addSeg_eng(segs, 0.64f,0.70f, 0.64f,0.30f);
            addSeg_eng(segs, 0.64f,0.30f, 0.40f,0.12f);
            break;
        case '[':
            V(0.38f,0.12f,0.88f);
            H(0.38f,0.62f,0.88f);
            H(0.38f,0.62f,0.12f);
            break;
        case ']':
            V(0.62f,0.12f,0.88f);
            H(0.38f,0.62f,0.88f);
            H(0.38f,0.62f,0.12f);
            break;
        case '<':
            addSeg_eng(segs, 0.70f,0.82f, 0.30f,0.50f);
            addSeg_eng(segs, 0.70f,0.18f, 0.30f,0.50f);
            break;
        case '>':
            addSeg_eng(segs, 0.30f,0.82f, 0.70f,0.50f);
            addSeg_eng(segs, 0.30f,0.18f, 0.70f,0.50f);
            break;
        case '!':
            V(0.52f,0.28f,0.88f);
            H(0.48f,0.56f,0.12f);
            V(0.52f,0.12f,0.20f);
            break;
        case '?':
            H(0.22f,0.82f,0.88f);
            addSeg_eng(segs, 0.82f,0.88f, 0.52f,0.62f);
            V(0.52f,0.40f,0.62f);
            H(0.48f,0.56f,0.12f);
            V(0.52f,0.12f,0.20f);
            break;
        case '"':
            V(0.42f,0.70f,0.88f);
            V(0.62f,0.70f,0.88f);
            break;
        case '\'':
            V(0.52f,0.70f,0.88f);
            break;
        case '*':
            H(0.30f,0.74f,0.50f);
            addSeg_eng(segs, 0.34f,0.78f, 0.70f,0.22f);
            addSeg_eng(segs, 0.34f,0.22f, 0.70f,0.78f);
            break;
        case '#':
            V(0.38f,0.18f,0.82f);
            V(0.66f,0.18f,0.82f);
            H(0.24f,0.80f,0.62f);
            H(0.24f,0.80f,0.38f);
            break;
        case '@':
            // rough @: O + inner tail
            H(0.24f,0.78f,0.12f);
            H(0.24f,0.78f,0.88f);
            V(0.20f,0.18f,0.82f);
            V(0.82f,0.30f,0.82f);
            H(0.44f,0.82f,0.30f);
            V(0.58f,0.30f,0.70f);
            H(0.44f,0.70f,0.70f);
            break;
        case '&':
            // stylized &: loop + cross
            H(0.30f,0.70f,0.72f);
            V(0.30f,0.48f,0.72f);
            H(0.30f,0.70f,0.48f);
            addSeg_eng(segs, 0.30f,0.48f, 0.70f,0.12f);
            H(0.30f,0.78f,0.12f);
            break;
        case '%':
            addSeg_eng(segs, 0.82f,0.88f, 0.22f,0.12f);
            // two small boxes
            H(0.26f,0.38f,0.78f); H(0.26f,0.38f,0.90f);
            V(0.26f,0.78f,0.90f); V(0.38f,0.78f,0.90f);
            H(0.66f,0.78f,0.10f); H(0.66f,0.78f,0.22f);
            V(0.66f,0.10f,0.22f); V(0.78f,0.10f,0.22f);
            break;
        case '^':
            addSeg_eng(segs, 0.30f,0.62f, 0.52f,0.88f);
            addSeg_eng(segs, 0.74f,0.62f, 0.52f,0.88f);
            break;
        case '~':
            addSeg_eng(segs, 0.24f,0.56f, 0.40f,0.64f);
            addSeg_eng(segs, 0.40f,0.64f, 0.60f,0.48f);
            addSeg_eng(segs, 0.60f,0.48f, 0.78f,0.56f);
            break;
        case '|':
            V(0.52f,0.12f,0.88f);
            break;

        case ' ':
            break;

        default:
            // fallback: clean box
            H(0.22f,0.78f,0.12f);
            H(0.22f,0.78f,0.88f);
            V(0.12f,0.22f,0.78f);
            V(0.88f,0.22f,0.78f);
            break;
    }
}

static float glyphAdvance(char c){
    if(c==' ') return 0.42f;
    // Narrow punctuation
    if(c=='.' || c==',' || c==':' || c==';' || c=='\'' || c=='"' || c=='|' ) return 0.48f;
    // Operators
    if(c=='-' || c=='+' || c=='=' || c=='*' || c=='/' || c=='\\') return 0.72f;
    // Brackets
    if(c=='(' || c==')' || c=='[' || c==']' || c=='<' || c=='>') return 0.70f;
    return 0.92f;
}

static std::unordered_map<char, std::vector<Seg2>> gGlyphLib;
static bool gGlyphLibReady = false;

static void buildGlyphLibrary(){
    if(gGlyphLibReady) return;
    gGlyphLib.reserve(64);

    auto put = [&](char c){
        std::vector<Seg2> segs;
        glyphSegments(c, segs);
        gGlyphLib[c] = std::move(segs);
    };

    for(char c='A'; c<='Z'; ++c) put(c);
    for(char c='0'; c<='9'; ++c) put(c);
    // Common punctuation/symbols used in HUD/debug
    const char* extras = ".,;:-_+=/\\()[]<>!?\"'*#@&%^~|";
    for(const char* p = extras; *p; ++p) put(*p);
    put(' ');

    gGlyphLibReady = true;
}

// -----------------------------
// UTF-8 decode helper
// -----------------------------
static inline bool utf8Next(const char* s, size_t n, size_t& i, char32_t& out){
    if(i >= n) return false;
    unsigned char c0 = (unsigned char)s[i];
    if(c0 < 0x80){ out = (char32_t)c0; i += 1; return true; }
    if((c0 & 0xE0) == 0xC0 && i+1 < n){
        unsigned char c1 = (unsigned char)s[i+1];
        out = (char32_t)(((c0 & 0x1F) << 6) | (c1 & 0x3F));
        i += 2; return true;
    }
    if((c0 & 0xF0) == 0xE0 && i+2 < n){
        unsigned char c1 = (unsigned char)s[i+1];
        unsigned char c2 = (unsigned char)s[i+2];
        out = (char32_t)(((c0 & 0x0F) << 12) | ((c1 & 0x3F) << 6) | (c2 & 0x3F));
        i += 3; return true;
    }
    if((c0 & 0xF8) == 0xF0 && i+3 < n){
        unsigned char c1 = (unsigned char)s[i+1];
        unsigned char c2 = (unsigned char)s[i+2];
        unsigned char c3 = (unsigned char)s[i+3];
        out = (char32_t)(((c0 & 0x07) << 18) | ((c1 & 0x3F) << 12) | ((c2 & 0x3F) << 6) | (c3 & 0x3F));
        i += 4; return true;
    }
    out = U'?'; i += 1; return true;
}

// -----------------------------
// Billboard label renderers (each vertex: pos.xyz + col.rgba = 7 floats)
// -----------------------------

// ASCII-only label
static void appendLabelLines(std::vector<float>& vtx,
                             const std::string& text,
                             const glm::vec3& anchorWorld,
                             const glm::vec3& right,
                             const glm::vec3& up,
                             float scale,
                             const glm::vec4& col){
    float totalW = 0.0f;
    for(char c: text) totalW += glyphAdvance(c);
    float penX = -0.5f * totalW;
    float penY = 0.0f;

    for(char c: text){
        auto it = gGlyphLib.find(c);
        const std::vector<Seg2>* g = nullptr;
        std::vector<Seg2> tmp;
        if(it != gGlyphLib.end()){
            g = &it->second;
        } else {
            glyphSegments(c, tmp);
            g = &tmp;
        }
        for(const auto& s: *g){
            glm::vec3 A = anchorWorld + right * ((penX + s.a.x) * scale) + up * ((penY + s.a.y) * scale);
            glm::vec3 B = anchorWorld + right * ((penX + s.b.x) * scale) + up * ((penY + s.b.y) * scale);
            vtx.insert(vtx.end(), { A.x,A.y,A.z, col.r,col.g,col.b,col.a });
            vtx.insert(vtx.end(), { B.x,B.y,B.z, col.r,col.g,col.b,col.a });
        }
        penX += glyphAdvance(c);
    }
}

// appendLabelLinesUtf8 is defined in korFont.h (requires gGlyphLib32)
