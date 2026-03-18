#pragma once
#include <vector>
#include <unordered_map>

static inline void addSeg_num(std::vector<Seg2>& out, float x1, float y1, float x2, float y2){
    out.push_back({glm::vec2(x1,y1), glm::vec2(x2,y2)});
}

static void glyphSegmentsNumSpec(char c, std::vector<Seg2>& segs){
    segs.clear();

    auto H = [&](float x1,float x2,float y){ addSeg_num(segs, x1,y, x2,y); };
    auto V = [&](float x,float y1,float y2){ addSeg_num(segs, x,y1, x,y2); };

    switch(c){
        case '0':
            H(0.22f,0.78f,0.12f);
            H(0.22f,0.78f,0.88f);
            V(0.12f,0.22f,0.78f);
            V(0.88f,0.22f,0.78f);
            addSeg_num(segs, 0.28f,0.78f, 0.72f,0.22f);
            break;

        case '1':
            V(0.56f,0.16f,0.86f);
            H(0.42f,0.70f,0.86f);
            H(0.42f,0.72f,0.12f);
            break;

        case '2':
            H(0.22f,0.82f,0.86f);
            V(0.82f,0.54f,0.82f);
            H(0.22f,0.82f,0.50f);
            V(0.22f,0.18f,0.50f);
            H(0.22f,0.82f,0.14f);
            break;

        case '3':
            H(0.22f,0.82f,0.86f);
            H(0.32f,0.78f,0.50f);
            H(0.22f,0.82f,0.14f);
            V(0.82f,0.18f,0.82f);
            break;

        case '4':
            V(0.22f,0.50f,0.86f);
            H(0.22f,0.86f,0.50f);
            V(0.82f,0.14f,0.86f);
            break;

        case '5':
            H(0.22f,0.82f,0.86f);
            V(0.22f,0.50f,0.86f);
            H(0.22f,0.78f,0.50f);
            V(0.82f,0.14f,0.50f);
            H(0.22f,0.82f,0.14f);
            break;

        case '6':
            H(0.26f,0.82f,0.86f);
            V(0.26f,0.14f,0.86f);
            H(0.26f,0.78f,0.50f);
            V(0.82f,0.14f,0.50f);
            H(0.26f,0.82f,0.14f);
            break;

        case '7':
            H(0.22f,0.86f,0.86f);
            addSeg_num(segs, 0.86f,0.86f, 0.32f,0.14f);
            break;

        case '8':
            H(0.22f,0.78f,0.86f);
            H(0.22f,0.78f,0.50f);
            H(0.22f,0.78f,0.14f);
            V(0.12f,0.22f,0.42f);
            V(0.88f,0.22f,0.42f);
            V(0.12f,0.58f,0.78f);
            V(0.88f,0.58f,0.78f);
            break;

        case '9':
            H(0.22f,0.82f,0.86f);
            V(0.22f,0.50f,0.86f);
            H(0.26f,0.82f,0.50f);
            V(0.82f,0.14f,0.86f);
            H(0.26f,0.82f,0.14f);
            break;

        case '.':
            H(0.46f,0.54f,0.12f);
            V(0.50f,0.10f,0.18f);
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

// Extend gGlyphLib with digits and special chars (call after buildGlyphLibrary)
static void buildNumSpecLibrary(){
    auto put = [&](char c){
        std::vector<Seg2> segs;
        glyphSegmentsNumSpec(c, segs);
        gGlyphLib[c] = std::move(segs);
    };

    for(char c='0'; c<='9'; ++c) put(c);
    put('.');
}
