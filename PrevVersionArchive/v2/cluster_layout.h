#pragma once

#include <vector>
#include <cmath>
#include <glm/glm.hpp>

// ─── ClusterLayout: dynamic N-gon node layout ───────────────────────────────
//
// Replaces the hardcoded BASE_N=6 / 5-pentagon layout with a data-driven
// N-gon that adapts to the number of categories from economy.json / news.json.
//
// Usage:
//   ClusterLayout cl = buildCluster(numCats, branchCounts, catColors, ...);
//   // cl.centerIdx, cl.firstIdx, cl.isCenter(i), cl.isPolygon(i), etc.

struct NNode;  // forward-declared in main.mm

struct ClusterLayout {
    int numCategories  = 0;   // N  (actual data category count)
    int baseN          = 0;   // N + 1  (categories + center)
    int centerIdx      = -1;  // index of center node in global nodes[]
    int firstIdx       = -1;  // index of first polygon node in global nodes[]
    int totalNodes     = 0;   // total nodes added by this cluster
    glm::vec3 offset   = glm::vec3(0.0f);  // world-space cluster offset

    std::vector<int> branchCount;              // [numCategories] branches per category
    std::vector<int> branchStart;              // [numCategories] first branch global index
    std::vector<std::vector<int>> branchesOfParent; // branch indices per parent

    // ── Query helpers ──

    bool isCenter(int globalIdx) const {
        return globalIdx == centerIdx;
    }
    bool isPolygon(int globalIdx) const {
        return globalIdx >= firstIdx && globalIdx < firstIdx + numCategories;
    }
    bool isBranch(int globalIdx) const {
        if (globalIdx < firstIdx) return false;
        return !isCenter(globalIdx) && !isPolygon(globalIdx)
               && globalIdx < firstIdx + totalNodes;
    }
    bool isInCluster(int globalIdx) const {
        return globalIdx >= firstIdx && globalIdx < firstIdx + totalNodes;
    }
    int polygonLocalIdx(int globalIdx) const {
        return globalIdx - firstIdx;
    }
    // Which polygon-parent does this branch belong to? returns global parent idx, or -1
    int parentOfBranch(int globalIdx) const {
        for (int pi = 0; pi < numCategories; ++pi) {
            int s = branchStart[pi];
            int e = s + branchCount[pi];
            if (globalIdx >= s && globalIdx < e) return firstIdx + pi;
        }
        return -1;
    }
    // Get branchCount/branchStart for a polygon node (by global index)
    int getBranchCount(int polygonGlobalIdx) const {
        int li = polygonGlobalIdx - firstIdx;
        if (li < 0 || li >= numCategories) return 0;
        return branchCount[(size_t)li];
    }
    int getBranchStart(int polygonGlobalIdx) const {
        int li = polygonGlobalIdx - firstIdx;
        if (li < 0 || li >= numCategories) return 0;
        return branchStart[(size_t)li];
    }
};

// ── NNode struct (same as in main.mm, forward compatible) ────────────────────
struct NNode {
    glm::vec3 pos;
    glm::vec3 vel;
    glm::vec3 col;
};

// ── Build a complete cluster layout ──────────────────────────────────────────
//
// Creates N polygon nodes + 1 center node + variable branches, plus all edges.
// Returns a ClusterLayout describing the indices.

static inline ClusterLayout buildCluster(
    int numCats,
    const std::vector<int>&       branchCounts,   // branches per category
    const std::vector<glm::vec3>& catColors,       // color per category
    glm::vec3                     centerColor,
    glm::vec3                     worldOffset,
    float                         polyRadius,
    float                         rMin,
    float                         rMax,
    float                         spreadDeg,
    // Output references (appended to):
    std::vector<NNode>&                    nodes,
    std::vector<std::vector<int>>&         adj,
    std::vector<std::pair<int,int>>&       edges)
{
    ClusterLayout cl;
    cl.numCategories = numCats;
    cl.baseN         = numCats + 1;
    cl.offset        = worldOffset;
    cl.firstIdx      = (int)nodes.size();

    // ── 1. Polygon nodes ──
    for (int i = 0; i < numCats; i++) {
        float angle;
        if (numCats == 1) {
            angle = glm::radians(-90.0f);
        } else if (numCats == 2) {
            angle = glm::radians(i == 0 ? -90.0f : 90.0f);
        } else {
            float step = 360.0f / (float)numCats;
            angle = glm::radians(step * (float)i - 90.0f);
        }
        glm::vec3 p(std::cos(angle) * polyRadius, 0.0f, std::sin(angle) * polyRadius);
        p += worldOffset;
        glm::vec3 col = (i < (int)catColors.size()) ? catColors[(size_t)i]
                                                     : glm::vec3(0.5f);
        nodes.push_back({p, glm::vec3(0.0f), col});
    }

    // ── 2. Center node ──
    cl.centerIdx = (int)nodes.size();
    nodes.push_back({worldOffset, glm::vec3(0.0f), centerColor});

    // ── 3. Branch nodes ──
    cl.branchCount.resize((size_t)numCats, 0);
    cl.branchStart.resize((size_t)numCats, 0);
    cl.branchesOfParent.resize((size_t)numCats);

    glm::vec3 upAxis(0.0f, 1.0f, 0.0f);

    for (int pi = 0; pi < numCats; ++pi) {
        int brCnt = (pi < (int)branchCounts.size()) ? branchCounts[(size_t)pi] : 0;
        cl.branchCount[(size_t)pi] = brCnt;
        cl.branchStart[(size_t)pi] = (int)nodes.size();

        if (brCnt == 0) continue;

        glm::vec3 P   = nodes[(size_t)(cl.firstIdx + pi)].pos;
        glm::vec3 dir = P - worldOffset;
        float dl = glm::length(dir);
        if (dl < 1e-6f) dir = glm::vec3(1.0f, 0.0f, 0.0f);
        else dir /= dl;

        glm::vec3 side = glm::cross(upAxis, dir);
        float sl = glm::length(side);
        if (sl < 1e-6f) { side = glm::cross(glm::vec3(0,0,1), dir); sl = glm::length(side); }
        if (sl < 1e-6f) side = glm::vec3(1.0f, 0.0f, 0.0f);
        else side /= sl;

        float adjustedSpread = glm::radians(spreadDeg) * (float)brCnt / 6.0f;

        glm::vec3 catCol = (pi < (int)catColors.size()) ? catColors[(size_t)pi] * 0.95f
                                                        : glm::vec3(0.5f);

        for (int k = 0; k < brCnt; ++k) {
            float t = (brCnt <= 1) ? 0.5f : (float)k / (float)(brCnt - 1);
            float theta = (-adjustedSpread) + (2.0f * adjustedSpread) * t;
            float r = rMin + (rMax - rMin) * t;

            glm::vec3 pos = P + dir * r * std::cos(theta) + side * r * std::sin(theta);
            pos.y = 0.0f;

            int idx = (int)nodes.size();
            nodes.push_back({pos, glm::vec3(0.0f), catCol});
            cl.branchesOfParent[(size_t)pi].push_back(idx);
        }
    }

    cl.totalNodes = (int)nodes.size() - cl.firstIdx;

    // ── 4. Edges: complete graph among base nodes (polygon + center) ──
    adj.resize(nodes.size());
    for (int i = 0; i < cl.baseN; i++) {
        for (int j = i + 1; j < cl.baseN; j++) {
            int a = (i < numCats) ? cl.firstIdx + i : cl.centerIdx;
            int b = (j < numCats) ? cl.firstIdx + j : cl.centerIdx;
            adj[(size_t)a].push_back(b);
            adj[(size_t)b].push_back(a);
            edges.push_back({std::min(a,b), std::max(a,b)});
        }
    }

    // ── 5. Branch edges: parent→branch + chain between sibling branches ──
    for (int pi = 0; pi < numCats; ++pi) {
        const auto& br = cl.branchesOfParent[(size_t)pi];
        int parentIdx = cl.firstIdx + pi;
        for (int bi = 0; bi < (int)br.size(); ++bi) {
            int b = br[(size_t)bi];
            adj[(size_t)parentIdx].push_back(b);
            adj[(size_t)b].push_back(parentIdx);
            edges.push_back({std::min(parentIdx, b), std::max(parentIdx, b)});

            if (bi + 1 < (int)br.size()) {
                int b2 = br[(size_t)(bi + 1)];
                adj[(size_t)b].push_back(b2);
                adj[(size_t)b2].push_back(b);
                edges.push_back({std::min(b, b2), std::max(b, b2)});
            }
        }
    }

    return cl;
}
