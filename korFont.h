#pragma once
#include <vector>
#include <unordered_map>
#include <cmath>

// ================================================================
// korFont.h  —  Complete Hangul Jamo Composition Renderer
//
// Coordinate system: 0~1 box, Y=0 bottom, Y=1 top (OpenGL standard)
// Same convention as engFont.h
// ================================================================

static inline void addSeg_kor(std::vector<Seg2>& out,
                               float x1,float y1,float x2,float y2){
    out.push_back({glm::vec2(x1,y1), glm::vec2(x2,y2)});
}

// KorBox: sub-region within a 0~1 glyph box where a jamo is placed
// Local coords (lx,ly) in 0~1 → real coords via linear mapping
struct KorBox { float x0,y0,x1,y1; };

static inline void emit(std::vector<Seg2>& out, const KorBox& b,
                        float lx1,float ly1,float lx2,float ly2){
    float wx = b.x1-b.x0, wy = b.y1-b.y0;
    addSeg_kor(out,
        b.x0+lx1*wx, b.y0+ly1*wy,
        b.x0+lx2*wx, b.y0+ly2*wy);
}

// ----------------------------------------------------------------
// 초성 19개 (local 0~1 coords, Y=0 bottom, Y=1 top)
// ----------------------------------------------------------------
static void jamo_cho(int idx, std::vector<Seg2>& out, const KorBox& b){
    auto H=[&](float x1,float x2,float y){ emit(out,b,x1,y,x2,y); };
    auto V=[&](float x,float y1,float y2){ emit(out,b,x,y1,x,y2); };
    auto D=[&](float x1,float y1,float x2,float y2){ emit(out,b,x1,y1,x2,y2); };

    switch(idx){
        case 0: // ㄱ
            H(0.1f, 0.9f, 0.9f);
            V(0.9f, 0.1f, 0.9f);
            break;
        case 1: // ㄲ
            H(0.05f, 0.45f, 0.9f); V(0.45f, 0.1f, 0.9f);
            H(0.55f, 0.95f, 0.9f); V(0.95f, 0.1f, 0.9f);
            break;
        case 2: // ㄴ
            V(0.1f, 0.1f, 0.9f);
            H(0.1f, 0.9f, 0.1f);
            break;
        case 3: // ㄷ
            H(0.1f, 0.9f, 0.9f);
            V(0.1f, 0.1f, 0.9f);
            H(0.1f, 0.9f, 0.1f);
            break;
        case 4: // ㄸ
            H(0.05f, 0.45f, 0.9f); V(0.05f, 0.1f, 0.9f); H(0.05f, 0.45f, 0.1f);
            H(0.55f, 0.95f, 0.9f); V(0.55f, 0.1f, 0.9f); H(0.55f, 0.95f, 0.1f);
            break;
        case 5: // ㄹ — correct shape: top ㄱ shape + bottom ㄴ shape connected
            // Top part (ㄱ모양): top bar → right down → mid bar
            H(0.1f, 0.9f, 0.9f);    // top bar
            V(0.9f, 0.55f, 0.9f);   // right side (top to mid)
            H(0.1f, 0.9f, 0.55f);   // middle bar
            // Bottom part (ㄴ모양): left down → bottom bar
            V(0.1f, 0.1f, 0.55f);   // left side (mid to bottom)
            H(0.1f, 0.9f, 0.1f);    // bottom bar
            break;
        case 6: // ㅁ
            H(0.1f, 0.9f, 0.9f);
            H(0.1f, 0.9f, 0.1f);
            V(0.1f, 0.1f, 0.9f);
            V(0.9f, 0.1f, 0.9f);
            break;
        case 7: // ㅂ — two top verticals + middle bar connects + outer sides + bottom bar
            V(0.3f, 0.5f, 0.9f);    // inner left vertical (top half)
            V(0.7f, 0.5f, 0.9f);    // inner right vertical (top half)
            H(0.1f, 0.9f, 0.5f);    // middle horizontal bar
            V(0.1f, 0.1f, 0.5f);    // outer left (bottom half)
            V(0.9f, 0.1f, 0.5f);    // outer right (bottom half)
            H(0.1f, 0.9f, 0.1f);    // bottom bar
            break;
        case 8: // ㅃ
            V(0.15f, 0.5f, 0.9f); V(0.38f, 0.5f, 0.9f);
            H(0.02f, 0.48f, 0.5f); V(0.02f, 0.1f, 0.5f); V(0.48f, 0.1f, 0.5f);
            H(0.02f, 0.48f, 0.1f);
            V(0.62f, 0.5f, 0.9f); V(0.85f, 0.5f, 0.9f);
            H(0.52f, 0.98f, 0.5f); V(0.52f, 0.1f, 0.5f); V(0.98f, 0.1f, 0.5f);
            H(0.52f, 0.98f, 0.1f);
            break;
        case 9: // ㅅ
            D(0.5f, 0.9f, 0.1f, 0.1f);
            D(0.5f, 0.9f, 0.9f, 0.1f);
            break;
        case 10: // ㅆ
            D(0.28f, 0.9f, 0.05f, 0.1f); D(0.28f, 0.9f, 0.50f, 0.1f);
            D(0.72f, 0.9f, 0.50f, 0.1f); D(0.72f, 0.9f, 0.95f, 0.1f);
            break;
        case 11: // ㅇ  octagon circle
            emit(out,b, 0.3f,0.9f, 0.7f,0.9f);
            emit(out,b, 0.7f,0.9f, 0.9f,0.7f);
            emit(out,b, 0.9f,0.7f, 0.9f,0.3f);
            emit(out,b, 0.9f,0.3f, 0.7f,0.1f);
            emit(out,b, 0.7f,0.1f, 0.3f,0.1f);
            emit(out,b, 0.3f,0.1f, 0.1f,0.3f);
            emit(out,b, 0.1f,0.3f, 0.1f,0.7f);
            emit(out,b, 0.1f,0.7f, 0.3f,0.9f);
            break;
        case 12: // ㅈ
            H(0.1f, 0.9f, 0.9f);
            D(0.5f, 0.75f, 0.1f, 0.1f);
            D(0.5f, 0.75f, 0.9f, 0.1f);
            break;
        case 13: // ㅉ
            H(0.05f, 0.45f, 0.9f);
            D(0.25f, 0.75f, 0.05f, 0.1f); D(0.25f, 0.75f, 0.45f, 0.1f);
            H(0.55f, 0.95f, 0.9f);
            D(0.75f, 0.75f, 0.55f, 0.1f); D(0.75f, 0.75f, 0.95f, 0.1f);
            break;
        case 14: // ㅊ
            H(0.35f, 0.65f, 0.95f);
            H(0.1f, 0.9f, 0.78f);
            D(0.5f, 0.65f, 0.1f, 0.1f);
            D(0.5f, 0.65f, 0.9f, 0.1f);
            break;
        case 15: // ㅋ
            H(0.1f, 0.9f, 0.9f);
            V(0.9f, 0.1f, 0.9f);
            H(0.1f, 0.9f, 0.5f);
            break;
        case 16: // ㅌ
            H(0.1f, 0.9f, 0.9f);
            H(0.1f, 0.9f, 0.5f);
            H(0.1f, 0.9f, 0.1f);
            V(0.1f, 0.1f, 0.9f);
            break;
        case 17: // ㅍ — top bar + bottom bar + 2 inner verticals (NOT 3)
            H(0.1f, 0.9f, 0.9f);
            H(0.1f, 0.9f, 0.1f);
            V(0.33f, 0.1f, 0.9f);
            V(0.67f, 0.1f, 0.9f);
            break;
        case 18: // ㅎ
            H(0.35f, 0.65f, 0.95f);
            H(0.1f, 0.9f, 0.78f);
            // lower circle
            emit(out,b, 0.3f,0.60f, 0.7f,0.60f);
            emit(out,b, 0.7f,0.60f, 0.85f,0.45f);
            emit(out,b, 0.85f,0.45f, 0.85f,0.25f);
            emit(out,b, 0.85f,0.25f, 0.7f,0.10f);
            emit(out,b, 0.7f,0.10f, 0.3f,0.10f);
            emit(out,b, 0.3f,0.10f, 0.15f,0.25f);
            emit(out,b, 0.15f,0.25f, 0.15f,0.45f);
            emit(out,b, 0.15f,0.45f, 0.3f,0.60f);
            break;
        default: break;
    }
}

// ----------------------------------------------------------------
// 중성 21개 (local 0~1, Y=0 bottom, Y=1 top)
//
// For vertical vowels (ㅏㅐㅑ etc): the vertical stem sits at x=0.0
// so it aligns with the right edge of the choseong box.
// The tick extends rightward into the vowel box space.
// ----------------------------------------------------------------
static void jamo_jung(int idx, std::vector<Seg2>& out, const KorBox& b){
    auto H=[&](float x1,float x2,float y){ emit(out,b,x1,y,x2,y); };
    auto V=[&](float x,float y1,float y2){ emit(out,b,x,y1,x,y2); };

    switch(idx){
        case 0: // ㅏ  stem at left edge + right tick
            V(0.0f, 0.05f, 0.95f);
            H(0.0f, 0.85f, 0.55f);
            break;
        case 1: // ㅐ  ㅏ + second vertical
            V(0.0f, 0.05f, 0.95f);
            H(0.0f, 0.55f, 0.55f);
            V(0.75f, 0.05f, 0.95f);
            break;
        case 2: // ㅑ  stem + two ticks
            V(0.0f, 0.05f, 0.95f);
            H(0.0f, 0.85f, 0.65f);
            H(0.0f, 0.85f, 0.40f);
            break;
        case 3: // ㅒ  ㅑ + second vertical
            V(0.0f, 0.05f, 0.95f);
            H(0.0f, 0.55f, 0.65f);
            H(0.0f, 0.55f, 0.40f);
            V(0.75f, 0.05f, 0.95f);
            break;
        case 4: // ㅓ  stem at right + left tick
            V(1.0f, 0.05f, 0.95f);
            H(0.15f, 1.0f, 0.55f);
            break;
        case 5: // ㅔ  left vertical + tick + stem at right
            V(0.25f, 0.05f, 0.95f);
            H(0.25f, 1.0f, 0.55f);
            V(1.0f, 0.05f, 0.95f);
            break;
        case 6: // ㅕ  stem at right + two left ticks
            V(1.0f, 0.05f, 0.95f);
            H(0.15f, 1.0f, 0.65f);
            H(0.15f, 1.0f, 0.40f);
            break;
        case 7: // ㅖ  left vertical + two ticks + stem
            V(0.25f, 0.05f, 0.95f);
            H(0.25f, 1.0f, 0.65f);
            H(0.25f, 1.0f, 0.40f);
            V(1.0f, 0.05f, 0.95f);
            break;
        case 8: // ㅗ  horizontal bar + up tick
            H(0.05f, 0.95f, 0.0f);
            V(0.5f, 0.0f, 0.95f);
            break;
        case 9: // ㅘ  ㅗ left + ㅏ right
            H(0.05f, 0.55f, 0.0f);
            V(0.3f, 0.0f, 0.95f);
            V(0.7f, 0.05f, 0.95f);
            H(0.7f, 0.95f, 0.5f);
            break;
        case 10: // ㅙ  ㅗ + ㅐ
            H(0.05f, 0.45f, 0.0f);
            V(0.25f, 0.0f, 0.95f);
            V(0.58f, 0.05f, 0.95f);
            H(0.58f, 0.78f, 0.5f);
            V(0.92f, 0.05f, 0.95f);
            break;
        case 11: // ㅚ  ㅗ + ㅣ
            H(0.05f, 0.6f, 0.0f);
            V(0.3f, 0.0f, 0.95f);
            V(0.85f, 0.05f, 0.95f);
            break;
        case 12: // ㅛ  horizontal bar + two up ticks
            H(0.05f, 0.95f, 0.0f);
            V(0.35f, 0.0f, 0.95f);
            V(0.65f, 0.0f, 0.95f);
            break;
        case 13: // ㅜ  horizontal bar + down tick
            H(0.05f, 0.95f, 1.0f);
            V(0.5f, 0.05f, 1.0f);
            break;
        case 14: // ㅝ  ㅜ left + ㅓ right
            H(0.05f, 0.55f, 1.0f);
            V(0.3f, 0.05f, 1.0f);
            V(0.7f, 0.05f, 0.95f);
            H(0.5f, 0.7f, 0.5f);
            break;
        case 15: // ㅞ  ㅜ + ㅔ
            H(0.05f, 0.45f, 1.0f);
            V(0.25f, 0.05f, 1.0f);
            V(0.58f, 0.05f, 0.95f);
            H(0.58f, 0.78f, 0.5f);
            V(0.92f, 0.05f, 0.95f);
            break;
        case 16: // ㅟ  ㅜ + ㅣ
            H(0.05f, 0.6f, 1.0f);
            V(0.3f, 0.05f, 1.0f);
            V(0.85f, 0.05f, 0.95f);
            break;
        case 17: // ㅠ  horizontal bar + two down ticks
            H(0.05f, 0.95f, 1.0f);
            V(0.35f, 0.05f, 1.0f);
            V(0.65f, 0.05f, 1.0f);
            break;
        case 18: // ㅡ  single horizontal bar at vertical center
            H(0.05f, 0.95f, 0.5f);
            break;
        case 19: // ㅢ  ㅡ + ㅣ
            H(0.05f, 0.7f, 0.5f);
            V(0.85f, 0.05f, 0.95f);
            break;
        case 20: // ㅣ  stem at left edge (aligns with cho right edge)
            V(0.0f, 0.05f, 0.95f);
            break;
        default: break;
    }
}

// ----------------------------------------------------------------
// 종성 — reuse 초성 glyphs via mapping table
// ----------------------------------------------------------------
static void jamo_jong(int idx, std::vector<Seg2>& out, const KorBox& b){
    if(idx == 0) return;
    static const int jong2cho[] = {
        -1,  0,  1,  0,  2,  2,  2,  3,
         5,  5,  5,  5,  5,  5,  5,  5,
         6,  7,  7,  9, 10, 11, 12, 14,
        15, 16, 17, 18
    };
    if(idx < 0 || idx > 27) return;
    int cho = jong2cho[idx];
    if(cho < 0) return;
    jamo_cho(cho, out, b);
}

// ----------------------------------------------------------------
// Hangul syllable → line segments
// ----------------------------------------------------------------
static void hangulToSegs(char32_t cp, std::vector<Seg2>& out){
    out.clear();
    if(cp < 0xAC00 || cp > 0xD7A3){
        addSeg_kor(out, 0.1f,0.1f, 0.9f,0.1f);
        addSeg_kor(out, 0.9f,0.1f, 0.9f,0.9f);
        addSeg_kor(out, 0.9f,0.9f, 0.1f,0.9f);
        addSeg_kor(out, 0.1f,0.9f, 0.1f,0.1f);
        return;
    }

    int code = (int)(cp - 0xAC00);
    int jong = code % 28;
    int jung = (code / 28) % 21;
    int cho  = code / 28 / 21;

    // Horizontal vowels: ㅗ(8)~ㅢ(19) except ㅣ(20) which is vertical
    bool wide = (jung >= 8 && jung <= 19);
    bool hasJong = (jong != 0);

    // Layout sub-boxes: {x0, y0(bottom), x1, y1(top)}
    // Vowel stem aligns with cho edge via 0.0/1.0 in local coords
    KorBox bCho, bJung, bJong;

    if(!wide){
        // VERTICAL vowel: cho on left, jung on right
        // jung x=0.0 aligns with cho right edge (both at global x=0.55)
        if(!hasJong){
            bCho  = { 0.03f, 0.05f, 0.55f, 0.95f };
            bJung = { 0.55f, 0.05f, 0.97f, 0.95f };
        } else {
            bCho  = { 0.03f, 0.38f, 0.55f, 0.95f };
            bJung = { 0.55f, 0.35f, 0.97f, 0.95f };
            bJong = { 0.05f, 0.03f, 0.95f, 0.35f };
        }
    } else {
        // HORIZONTAL vowel: cho on top, jung below
        // jung y=1.0 (for ㅜ) or y=0.0 (for ㅗ) aligns with cho bottom
        if(!hasJong){
            bCho  = { 0.10f, 0.50f, 0.90f, 0.95f };
            bJung = { 0.03f, 0.05f, 0.97f, 0.50f };
        } else {
            bCho  = { 0.10f, 0.62f, 0.90f, 0.95f };
            bJung = { 0.03f, 0.32f, 0.97f, 0.62f };
            bJong = { 0.05f, 0.03f, 0.95f, 0.32f };
        }
    }

    jamo_cho (cho,  out, bCho);
    jamo_jung(jung, out, bJung);
    if(hasJong) jamo_jong(jong, out, bJong);
}

// ----------------------------------------------------------------
// Cache & build
// ----------------------------------------------------------------
static std::unordered_map<char32_t, std::vector<Seg2>> gGlyphLib32;
static bool gGlyphLib32Ready = false;

static void buildHangulLibrary(){
    // Lazy: we cache per-codepoint on first use in appendLabelLinesUtf8.
    gGlyphLib32Ready = true;
}

static void glyphSegmentsHangul(char32_t cp, std::vector<Seg2>& segs){
    hangulToSegs(cp, segs);
}

// ----------------------------------------------------------------
// UTF-8 label renderer
// ----------------------------------------------------------------
static inline float hangulAdvance(){ return 1.15f; } // wider than before to prevent overlap
static inline float hangulLineHeight(){ return 1.35f; }

static void appendLabelLinesUtf8(std::vector<float>& vtx,
                                 const std::string& text,
                                 const glm::vec3& anchorWorld,
                                 const glm::vec3& right,
                                 const glm::vec3& up,
                                 float scale,
                                 const glm::vec4& col){
    // Build codepoint lines with wrapping (7 glyphs per line) and explicit '\n' support.
    std::vector<std::vector<char32_t>> lines;
    lines.emplace_back();

    int glyphCountInLine = 0;
    size_t i = 0;
    while(i < text.size()){
        char32_t cp;
        utf8Next(text.c_str(), text.size(), i, cp);

        if(cp == U'\n'){
            lines.emplace_back();
            glyphCountInLine = 0;
            continue;
        }

        // Wrap every 7 glyphs (counting all codepoints except '\n').
        if(glyphCountInLine >= 7){
            lines.emplace_back();
            glyphCountInLine = 0;
        }

        lines.back().push_back(cp);
        glyphCountInLine++;
    }

    // Render each line centered independently.
    for(size_t li = 0; li < lines.size(); ++li){
        const auto& L = lines[li];
        if(L.empty()) continue;

        float lineW = 0.0f;
        for(char32_t cp : L){
            if(cp <= 0x7F) lineW += glyphAdvance((char)cp);
            else           lineW += hangulAdvance();
        }

        float penX = -0.5f * lineW;
        float penY = -(float)li * (hangulLineHeight() * scale);
        glm::vec3 lineAnchor = anchorWorld + up * penY;

        for(char32_t cp : L){
            if(cp <= 0x7F){
                char c = (char)cp;
                auto it = gGlyphLib.find(c);
                const std::vector<Seg2>* g = nullptr;
                std::vector<Seg2> tmp;
                if(it != gGlyphLib.end()){ g = &it->second; }
                else { glyphSegments(c, tmp); g = &tmp; }

                for(const auto& s: *g){
                    glm::vec3 A = lineAnchor + right*((penX+s.a.x)*scale) + up*(s.a.y*scale);
                    glm::vec3 B = lineAnchor + right*((penX+s.b.x)*scale) + up*(s.b.y*scale);
                    vtx.insert(vtx.end(),{A.x,A.y,A.z,col.r,col.g,col.b,col.a});
                    vtx.insert(vtx.end(),{B.x,B.y,B.z,col.r,col.g,col.b,col.a});
                }
                penX += glyphAdvance(c);
            } else {
                auto it = gGlyphLib32.find(cp);
                if(it == gGlyphLib32.end()){
                    std::vector<Seg2> segs;
                    hangulToSegs(cp, segs);
                    gGlyphLib32[cp] = std::move(segs);
                    it = gGlyphLib32.find(cp);
                }

                for(const auto& s: it->second){
                    glm::vec3 A = lineAnchor + right*((penX+s.a.x)*scale) + up*(s.a.y*scale);
                    glm::vec3 B = lineAnchor + right*((penX+s.b.x)*scale) + up*(s.b.y*scale);
                    vtx.insert(vtx.end(),{A.x,A.y,A.z,col.r,col.g,col.b,col.a});
                    vtx.insert(vtx.end(),{B.x,B.y,B.z,col.r,col.g,col.b,col.a});
                }
                penX += hangulAdvance();
            }
        }
    }
}
