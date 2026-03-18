#include <glad/glad.h>
#include <GLFW/glfw3.h>
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/type_ptr.hpp>

#include <vector>
#include <algorithm>
#include <iostream>
#include <cmath>
#include <random>

// -----------------------------
// helpers
// -----------------------------
static inline float clampf(float v, float lo, float hi) { return v < lo ? lo : (v > hi ? hi : v); }
static inline float lerpf(float a, float b, float t) { return a + (b - a) * t; }

static inline void pushVert(std::vector<float>& out, const glm::vec3& p, const glm::vec4& c) {
    out.push_back(p.x); out.push_back(p.y); out.push_back(p.z);
    out.push_back(c.r); out.push_back(c.g); out.push_back(c.b); out.push_back(c.a);
}
static inline void pushLine(std::vector<float>& out,
                            const glm::vec3& a, const glm::vec3& b,
                            const glm::vec4& ca, const glm::vec4& cb) {
    pushVert(out, a, ca);
    pushVert(out, b, cb);
}

// --- Added: triangle/quad helpers for solid faces ---
static inline void pushTri(std::vector<float>& out,
                           const glm::vec3& a, const glm::vec3& b, const glm::vec3& c,
                           const glm::vec4& col) {
    pushVert(out, a, col);
    pushVert(out, b, col);
    pushVert(out, c, col);
}

static inline void pushQuadAsTris(std::vector<float>& out,
                                 const glm::vec3& p0, const glm::vec3& p1,
                                 const glm::vec3& p2, const glm::vec3& p3,
                                 const glm::vec4& col) {
    // (p0,p1,p2) and (p0,p2,p3)
    pushTri(out, p0, p1, p2, col);
    pushTri(out, p0, p2, p3, col);
}

// -----------------------------
// Mouse-driven orbit camera + FPS toggle
// -----------------------------
static int   gW = 1000, gH = 800;
static float gYaw = 0.45f;
static float gPitch = 0.25f;
static float gDist = 10.0f;

static bool   gDragging = false;
static double gLastX = 0.0, gLastY = 0.0;

// Player (WASD) + TAB toggle
static bool gPlayerMode = false;     // toggled by TAB
static bool gPrevTabDown = false;
static glm::vec3 gPlayerPos = glm::vec3(0.0f, 0.0f, 0.0f);

// -----------------------------
// callbacks
// -----------------------------
static void framebuffer_size_callback(GLFWwindow*, int w, int h) {
    gW = std::max(1, w);
    gH = std::max(1, h);
    glViewport(0, 0, gW, gH);
}

static void mouse_button_callback(GLFWwindow* win, int button, int action, int /*mods*/) {
    if (gPlayerMode) return; // FPS mode: no drag-rotate
    if (button == GLFW_MOUSE_BUTTON_LEFT) {
        if (action == GLFW_PRESS) {
            gDragging = true;
            glfwGetCursorPos(win, &gLastX, &gLastY);
        } else if (action == GLFW_RELEASE) {
            gDragging = false;
        }
    }
}

static void cursor_pos_callback(GLFWwindow* /*win*/, double x, double y) {
    // FPS: free-look
    if (gPlayerMode) {
        static bool first = true;
        if (first) { gLastX = x; gLastY = y; first = false; }

        double dx = x - gLastX;
        double dy = y - gLastY;
        gLastX = x;
        gLastY = y;

        gYaw   += (float)dx * 0.0025f;
        gPitch += (float)dy * 0.0025f;
        gPitch = clampf(gPitch, -1.2f, 1.2f);
        return;
    }

    // Orbit: drag rotate
    if (!gDragging) return;
    double dx = x - gLastX;
    double dy = y - gLastY;
    gLastX = x;
    gLastY = y;

    gYaw   += (float)dx * 0.005f;
    gPitch += (float)dy * 0.005f;
    gPitch = clampf(gPitch, -1.2f, 1.2f);
}

static void scroll_callback(GLFWwindow* /*win*/, double /*xoff*/, double yoff) {
    if (gPlayerMode) return; // FPS mode: ignore orbit zoom
    gDist -= (float)yoff * 0.9f;
    gDist = clampf(gDist, 0.6f, 220.0f);
}

// -----------------------------
// shader utils
// -----------------------------
static GLuint compileShader(GLenum type, const char* src) {
    GLuint s = glCreateShader(type);
    glShaderSource(s, 1, &src, nullptr);
    glCompileShader(s);
    GLint ok = 0;
    glGetShaderiv(s, GL_COMPILE_STATUS, &ok);
    if (!ok) {
        GLint len = 0;
        glGetShaderiv(s, GL_INFO_LOG_LENGTH, &len);
        std::vector<char> log((size_t)len + 1);
        glGetShaderInfoLog(s, len, nullptr, log.data());
        std::cerr << "[Shader Compile Error]\n" << log.data() << "\n";
    }
    return s;
}
static GLuint linkProgram(GLuint vs, GLuint fs) {
    GLuint p = glCreateProgram();
    glAttachShader(p, vs);
    glAttachShader(p, fs);
    glLinkProgram(p);
    GLint ok = 0;
    glGetProgramiv(p, GL_LINK_STATUS, &ok);
    if (!ok) {
        GLint len = 0;
        glGetProgramiv(p, GL_INFO_LOG_LENGTH, &len);
        std::vector<char> log((size_t)len + 1);
        glGetProgramInfoLog(p, len, nullptr, log.data());
        std::cerr << "[Program Link Error]\n" << log.data() << "\n";
    }
    return p;
}

static const char* kVS = R"(
#version 330 core
layout (location = 0) in vec3 aPos;
layout (location = 1) in vec4 aCol;
uniform mat4 uMVP;
uniform float uAlphaMul;
out vec4 vCol;
void main(){
    gl_Position = uMVP * vec4(aPos, 1.0);
    vCol = vec4(aCol.rgb, aCol.a * uAlphaMul);
    gl_PointSize = 9.0;
}
)";

static const char* kFS = R"(
#version 330 core
in vec4 vCol;
out vec4 FragColor;
void main(){
    FragColor = vCol;
}
)";

// -----------------------------
// Building geometry (wireframe walls 느낌)
// -----------------------------
struct Building {
    glm::vec3 c;   // center (y = gridY)
    float w;       // half width  (x)
    float d;       // half depth  (z)
    float h0;      // base height
    float phase;   // animation phase
    int   tiers;   // 1~3 (setback)
};

// --- Added: emit solid box faces for occlusion ---
static void emitBuildingFaces(std::vector<float>& outTris,
                              const Building& b,
                              float gridY,
                              float time,
                              const glm::vec4& faceCol)
{
    // Match the same breathing + tier logic as emitBuildingWalls
    float breath = 0.92f + 0.10f * std::sin(time * 0.25f + b.phase);
    float H = b.h0 * breath;

    int tiers = std::max(1, std::min(3, b.tiers));
    float yBase = gridY;
    float w = b.w;
    float d = b.d;

    for (int t = 0; t < tiers; t++) {
        float tierFrac = (tiers == 1) ? 1.0f : (1.0f - (float)t / (float)tiers);
        float ht = H * (0.55f + 0.45f * tierFrac);
        float yTop = yBase + ht;

        // 8 corners
        glm::vec3 p000 = b.c + glm::vec3(-w, yBase - b.c.y, -d);
        glm::vec3 p100 = b.c + glm::vec3( w, yBase - b.c.y, -d);
        glm::vec3 p110 = b.c + glm::vec3( w, yBase - b.c.y,  d);
        glm::vec3 p010 = b.c + glm::vec3(-w, yBase - b.c.y,  d);

        glm::vec3 p001 = b.c + glm::vec3(-w, yTop - b.c.y, -d);
        glm::vec3 p101 = b.c + glm::vec3( w, yTop - b.c.y, -d);
        glm::vec3 p111 = b.c + glm::vec3( w, yTop - b.c.y,  d);
        glm::vec3 p011 = b.c + glm::vec3(-w, yTop - b.c.y,  d);

        // 6 faces (as quads -> 2 tris each)
        // bottom
        pushQuadAsTris(outTris, p000, p100, p110, p010, faceCol);
        // top
        pushQuadAsTris(outTris, p001, p101, p111, p011, faceCol);
        // -Z
        pushQuadAsTris(outTris, p000, p100, p101, p001, faceCol);
        // +Z
        pushQuadAsTris(outTris, p010, p110, p111, p011, faceCol);
        // -X
        pushQuadAsTris(outTris, p000, p010, p011, p001, faceCol);
        // +X
        pushQuadAsTris(outTris, p100, p110, p111, p101, faceCol);

        // next tier
        yBase = yTop;
        w *= 0.82f;
        d *= 0.82f;
        if (w < 0.8f || d < 0.8f) break;
    }
}

static void emitBuildingWalls(std::vector<float>& outLines,
                              const Building& b,
                              float gridY,
                              float time,
                              const glm::vec4& edgeCol,
                              const glm::vec4& wallCol,
                              const glm::vec4& seamCol)
{
    // height breathing (작게)
    float breath = 0.92f + 0.10f * std::sin(time * 0.25f + b.phase);
    float H = b.h0 * breath;

    // tiers (setback) : 위로 갈수록 살짝 좁아지는 박스 1~3개
    int tiers = std::max(1, std::min(3, b.tiers));
    float yBase = gridY;

    float w = b.w;
    float d = b.d;

    for (int t = 0; t < tiers; t++) {
        float tierFrac = (tiers == 1) ? 1.0f : (1.0f - (float)t / (float)tiers);
        float ht = H * (0.55f + 0.45f * tierFrac);
        float yTop = yBase + ht;

        // corners
        glm::vec3 p000 = b.c + glm::vec3(-w, yBase - b.c.y, -d);
        glm::vec3 p100 = b.c + glm::vec3( w, yBase - b.c.y, -d);
        glm::vec3 p110 = b.c + glm::vec3( w, yBase - b.c.y,  d);
        glm::vec3 p010 = b.c + glm::vec3(-w, yBase - b.c.y,  d);

        glm::vec3 p001 = b.c + glm::vec3(-w, yTop - b.c.y, -d);
        glm::vec3 p101 = b.c + glm::vec3( w, yTop - b.c.y, -d);
        glm::vec3 p111 = b.c + glm::vec3( w, yTop - b.c.y,  d);
        glm::vec3 p011 = b.c + glm::vec3(-w, yTop - b.c.y,  d);

        // outer edges (강조)
        pushLine(outLines, p000, p100, edgeCol, edgeCol);
        pushLine(outLines, p100, p110, edgeCol, edgeCol);
        pushLine(outLines, p110, p010, edgeCol, edgeCol);
        pushLine(outLines, p010, p000, edgeCol, edgeCol);

        pushLine(outLines, p001, p101, edgeCol, edgeCol);
        pushLine(outLines, p101, p111, edgeCol, edgeCol);
        pushLine(outLines, p111, p011, edgeCol, edgeCol);
        pushLine(outLines, p011, p001, edgeCol, edgeCol);

        pushLine(outLines, p000, p001, edgeCol, edgeCol);
        pushLine(outLines, p100, p101, edgeCol, edgeCol);
        pushLine(outLines, p110, p111, edgeCol, edgeCol);
        pushLine(outLines, p010, p011, edgeCol, edgeCol);

        // wall “panels” 느낌: 수평 밴드 + 수직 스트럿
        // - 색칠 대신 라인 밀도/패턴으로 실체감을 줌
        const float yStep = 1.25f;
        for (float y = yBase + yStep; y < yTop - 0.001f; y += yStep) {
            float a = wallCol.a * (0.55f + 0.45f * std::sin(time * 0.15f + b.phase + y * 0.03f));
            glm::vec4 cH(wallCol.r, wallCol.g, wallCol.b, a);

            // perimeter ring
            glm::vec3 q0 = b.c + glm::vec3(-w, y - b.c.y, -d);
            glm::vec3 q1 = b.c + glm::vec3( w, y - b.c.y, -d);
            glm::vec3 q2 = b.c + glm::vec3( w, y - b.c.y,  d);
            glm::vec3 q3 = b.c + glm::vec3(-w, y - b.c.y,  d);
            pushLine(outLines, q0, q1, cH, cH);
            pushLine(outLines, q1, q2, cH, cH);
            pushLine(outLines, q2, q3, cH, cH);
            pushLine(outLines, q3, q0, cH, cH);
        }

        // vertical mullions on each face
        const float xStep = 1.6f;
        for (float x = -w + xStep; x < w - 0.001f; x += xStep) {
            glm::vec4 cV(seamCol.r, seamCol.g, seamCol.b,
                         seamCol.a * 0.65f);
            glm::vec3 a0 = b.c + glm::vec3(x, yBase - b.c.y, -d);
            glm::vec3 a1 = b.c + glm::vec3(x, yTop  - b.c.y, -d);
            glm::vec3 b0 = b.c + glm::vec3(x, yBase - b.c.y,  d);
            glm::vec3 b1 = b.c + glm::vec3(x, yTop  - b.c.y,  d);
            pushLine(outLines, a0, a1, cV, cV);
            pushLine(outLines, b0, b1, cV, cV);
        }

        const float zStep = 1.6f;
        for (float z = -d + zStep; z < d - 0.001f; z += zStep) {
            glm::vec4 cV(seamCol.r, seamCol.g, seamCol.b,
                         seamCol.a * 0.65f);
            glm::vec3 a0 = b.c + glm::vec3(-w, yBase - b.c.y, z);
            glm::vec3 a1 = b.c + glm::vec3(-w, yTop  - b.c.y, z);
            glm::vec3 b0 = b.c + glm::vec3( w, yBase - b.c.y, z);
            glm::vec3 b1 = b.c + glm::vec3( w, yTop  - b.c.y, z);
            pushLine(outLines, a0, a1, cV, cV);
            pushLine(outLines, b0, b1, cV, cV);
        }

        // ------------------------------------------------------------
        // geometric facade add-ons: diagonal braces + chevron bands
        // (no fill; just structure lines so walls feel "not hollow")
        // ------------------------------------------------------------
        {
            // Base alpha scales with size; tiny tiers keep subtle
            float sizeK = clampf((w + d) * 0.12f, 0.0f, 1.0f);
            float aDiag = 0.05f + 0.10f * sizeK;
            float aChev = 0.04f + 0.08f * sizeK;

            // Slight animated shimmer
            float shimmer = 0.65f + 0.35f * std::sin(time * 0.6f + b.phase * 1.7f);

            glm::vec4 diagCol(seamCol.r, seamCol.g, seamCol.b, aDiag * shimmer);
            glm::vec4 chevCol(wallCol.r, wallCol.g, wallCol.b, aChev * (0.8f + 0.2f * shimmer));

            // Face helper corners
            // -Z face: p000,p100,p101,p001
            // +Z face: p010,p110,p111,p011
            // -X face: p000,p010,p011,p001
            // +X face: p100,p110,p111,p101

            // (1) Large X-braces on each face
            pushLine(outLines, p000, p101, diagCol, diagCol);
            pushLine(outLines, p100, p001, diagCol, diagCol);

            pushLine(outLines, p010, p111, diagCol, diagCol);
            pushLine(outLines, p110, p011, diagCol, diagCol);

            pushLine(outLines, p000, p011, diagCol, diagCol);
            pushLine(outLines, p010, p001, diagCol, diagCol);

            pushLine(outLines, p100, p111, diagCol, diagCol);
            pushLine(outLines, p110, p101, diagCol, diagCol);

            // (2) Chevron bands: repeated V patterns on the two Z faces
            // Choose a step proportional to width so pattern density is stable
            float stepX = std::max(1.8f, w * 0.55f);
            float stepY = 2.4f;

            for (float y = yBase + stepY; y < yTop - 0.6f; y += stepY) {
                // Alternate phase so rows don't look uniform
                float rowPhase = (std::fmod((y - yBase), stepY * 2.0f) < 0.001f) ? 0.0f : stepX * 0.5f;

                // -Z face chevrons
                for (float x = -w + stepX + rowPhase; x < w - 0.6f; x += stepX) {
                    glm::vec3 a = b.c + glm::vec3(x - stepX * 0.35f, y - b.c.y, -d);
                    glm::vec3 m = b.c + glm::vec3(x,                 y + stepY * 0.35f - b.c.y, -d);
                    glm::vec3 c0= b.c + glm::vec3(x + stepX * 0.35f, y - b.c.y, -d);
                    pushLine(outLines, a, m, chevCol, chevCol);
                    pushLine(outLines, m, c0, chevCol, chevCol);
                }

                // +Z face chevrons
                for (float x = -w + stepX + rowPhase; x < w - 0.6f; x += stepX) {
                    glm::vec3 a = b.c + glm::vec3(x - stepX * 0.35f, y - b.c.y, d);
                    glm::vec3 m = b.c + glm::vec3(x,                 y + stepY * 0.35f - b.c.y, d);
                    glm::vec3 c0= b.c + glm::vec3(x + stepX * 0.35f, y - b.c.y, d);
                    pushLine(outLines, a, m, chevCol, chevCol);
                    pushLine(outLines, m, c0, chevCol, chevCol);
                }
            }

            // (3) Corner "stitch" zigzags running vertically on all 4 corners
            // This creates a technical/exoskeleton vibe.
            glm::vec4 stitchCol(diagCol.r, diagCol.g, diagCol.b, diagCol.a * 0.75f);
            float zzz = 0.55f; // zig amplitude
            float yStepS = 1.6f;

            auto cornerZig = [&](const glm::vec3& base){
                bool flip = false;
                glm::vec3 prev = base;
                for (float y = yBase; y <= yTop + 0.001f; y += yStepS) {
                    glm::vec3 p = base + glm::vec3((flip ? zzz : -zzz), y - yBase, (flip ? -zzz : zzz));
                    pushLine(outLines, prev, p, stitchCol, stitchCol);
                    prev = p;
                    flip = !flip;
                }
            };

            cornerZig(p000);
            cornerZig(p100);
            cornerZig(p010);
            cornerZig(p110);
        }

        // next tier: 좁아지면서 위로 쌓임
        yBase = yTop;
        w *= 0.82f;
        d *= 0.82f;
        if (w < 0.8f || d < 0.8f) break;
    }
}

int main() {
    if (!glfwInit()) {
        std::cerr << "GLFW init failed\n";
        return 1;
    }

    glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR, 3);
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR, 3);
    glfwWindowHint(GLFW_OPENGL_PROFILE, GLFW_OPENGL_CORE_PROFILE);
    glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT, GL_TRUE);

    GLFWwindow* window = glfwCreateWindow(gW, gH, "TRON Grid City", nullptr, nullptr);
    if (!window) {
        std::cerr << "Window create failed\n";
        glfwTerminate();
        return 1;
    }

    glfwMakeContextCurrent(window);
    glfwSetFramebufferSizeCallback(window, framebuffer_size_callback);
    glfwSetMouseButtonCallback(window, mouse_button_callback);
    glfwSetCursorPosCallback(window, cursor_pos_callback);
    glfwSetScrollCallback(window, scroll_callback);

    if (!gladLoadGLLoader((GLADloadproc)glfwGetProcAddress)) {
        std::cerr << "GLAD load failed\n";
        glfwTerminate();
        return 1;
    }

    glEnable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA, GL_ONE);
    glEnable(GL_PROGRAM_POINT_SIZE);

    GLuint vs = compileShader(GL_VERTEX_SHADER, kVS);
    GLuint fs = compileShader(GL_FRAGMENT_SHADER, kFS);
    GLuint prog = linkProgram(vs, fs);
    glDeleteShader(vs);
    glDeleteShader(fs);

    // -----------------------------
    // TRON floor grid
    // -----------------------------
    std::vector<float> gridVerts;
    gridVerts.reserve(220000);

    const float gridY    = -3.6f * 0.85f;
    const float gridHalf = 85.0f;   // 공간 더 넓게
    const float gridStep = 0.75f;

    // player on grid
    gPlayerPos = glm::vec3(0.0f, gridY, 0.0f);

    // TRON cyan/blue palette (no red)
    const glm::vec3 tronC = glm::vec3(0.00f, 0.90f, 1.00f); // bright cyan
    const glm::vec3 tronB = glm::vec3(0.00f, 0.45f, 1.00f); // deep tron blue
    auto pushG = [&](float x, float y, float z, float a) {
        gridVerts.push_back(x); gridVerts.push_back(y); gridVerts.push_back(z);
        gridVerts.push_back(tronC.r); gridVerts.push_back(tronC.g); gridVerts.push_back(tronC.b); gridVerts.push_back(a);
    };

    // grid lines parallel to X
    for (float z = -gridHalf; z <= gridHalf + 1e-6f; z += gridStep) {
        float t = std::abs(z) / gridHalf;
        float a = 0.42f * (1.0f - clampf(t, 0.0f, 1.0f)) + 0.07f;
        if (std::abs(z) < 1e-6f) a = 0.78f;
        pushG(-gridHalf, gridY, z, a);
        pushG( gridHalf, gridY, z, a);
    }
    // grid lines parallel to Z
    for (float x = -gridHalf; x <= gridHalf + 1e-6f; x += gridStep) {
        float t = std::abs(x) / gridHalf;
        float a = 0.42f * (1.0f - clampf(t, 0.0f, 1.0f)) + 0.07f;
        if (std::abs(x) < 1e-6f) a = 0.78f;
        pushG(x, gridY, -gridHalf, a);
        pushG(x, gridY,  gridHalf, a);
    }

    GLuint vaoG, vboG;
    glGenVertexArrays(1, &vaoG);
    glGenBuffers(1, &vboG);
    glBindVertexArray(vaoG);
    glBindBuffer(GL_ARRAY_BUFFER, vboG);
    glBufferData(GL_ARRAY_BUFFER, gridVerts.size() * sizeof(float), gridVerts.data(), GL_STATIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    // player point (orbit only)
    GLuint vaoP, vboP;
    glGenVertexArrays(1, &vaoP);
    glGenBuffers(1, &vboP);
    glBindVertexArray(vaoP);
    glBindBuffer(GL_ARRAY_BUFFER, vboP);
    float playerVert[7] = { gPlayerPos.x, gPlayerPos.y, gPlayerPos.z, tronC.r, tronC.g, tronC.b, 1.0f };
    glBufferData(GL_ARRAY_BUFFER, sizeof(playerVert), playerVert, GL_STREAM_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    // -----------------------------
    // B) inner-city buildings (grid 내부, 외벽 느낌)
    // -----------------------------
    std::mt19937 rng(42);
    auto frand = [&](float a, float b) {
        std::uniform_real_distribution<float> d(a, b);
        return d(rng);
    };
    auto irand = [&](int a, int b) {
        std::uniform_int_distribution<int> d(a, b);
        return d(rng);
    };

    std::vector<Building> inner;
    inner.reserve(140);

    // city blocks aligned to grid
    const float lot = 6.0f;             // lot spacing
    const float margin = 10.0f;         // keep center area open
    const float innerMin = -gridHalf + 12.0f;
    const float innerMax =  gridHalf - 12.0f;

    for (float z = innerMin; z <= innerMax; z += lot) {
        for (float x = innerMin; x <= innerMax; x += lot) {
            // keep some empty streets
            if (std::abs(x) < margin && std::abs(z) < margin) continue;
            // random occupancy (도시 블럭처럼 띄엄띄엄)
            float p = frand(0.0f, 1.0f);
            if (p < 0.84f) continue;

            Building b;
            b.c = glm::vec3(x + frand(-1.2f, 1.2f), gridY, z + frand(-1.2f, 1.2f));
            float w = frand(1.2f, 3.8f);
            float d = frand(1.2f, 3.8f);
            // make some blocks wider/deeper
            if (frand(0.0f, 1.0f) > 0.7f) w *= frand(1.4f, 2.2f);
            if (frand(0.0f, 1.0f) > 0.7f) d *= frand(1.4f, 2.2f);

            b.w = w;
            b.d = d;
            b.h0 = frand(10.0f, 70.0f);
            b.phase = frand(0.0f, 6.2831853f);
            b.tiers = irand(1, 3);
            inner.push_back(b);
        }
    }

    GLuint vaoB, vboB;
    glGenVertexArrays(1, &vaoB);
    glGenBuffers(1, &vboB);
    glBindVertexArray(vaoB);
    glBindBuffer(GL_ARRAY_BUFFER, vboB);
    glBufferData(GL_ARRAY_BUFFER, 1, nullptr, GL_STREAM_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    // Faces (depth-only prepass) for occlusion
    GLuint vaoBF, vboBF;
    glGenVertexArrays(1, &vaoBF);
    glGenBuffers(1, &vboBF);
    glBindVertexArray(vaoBF);
    glBindBuffer(GL_ARRAY_BUFFER, vboBF);
    glBufferData(GL_ARRAY_BUFFER, 1, nullptr, GL_STREAM_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    std::vector<float> bLines;
    bLines.reserve(1200000);
    std::vector<float> bFaces;
    bFaces.reserve(1800000);

    // colors for buildings (edge stronger, walls subtle)
    glm::vec4 bEdge(tronC.r, tronC.g, tronC.b, 0.55f);
    glm::vec4 bWall(tronC.r, tronC.g, tronC.b, 0.22f);
    glm::vec4 bSeam(tronB.r, tronB.g, tronB.b, 0.12f);

    // -----------------------------
    // C) far skyline (도시 블럭스럽게: tiers + varied footprints + setbacks)
    // -----------------------------
    struct SkyB { glm::vec3 c; float w,d,h; int tiers; float phase; };
    std::vector<SkyB> sky;
    sky.reserve(240);

    // place skyline behind the playable area (far Z) + side walls
    const float skyZ = -gridHalf - 90.0f;
    const float skyZ2 =  gridHalf + 90.0f;
    const float skyX = -gridHalf - 90.0f;
    const float skyX2 =  gridHalf + 90.0f;

    auto addSkyStrip = [&](bool alongX, float fixed, float start, float end) {
        float cur = start;
        while (cur < end) {
            float bw = frand(4.0f, 18.0f);
            float gap = frand(1.2f, 6.0f);
            float bd = frand(4.0f, 18.0f);
            float hh = frand(12.0f, 110.0f) * frand(0.8f, 1.4f);

            SkyB s;
            if (alongX) {
                s.c = glm::vec3(cur + bw * 0.5f, gridY, fixed);
            } else {
                s.c = glm::vec3(fixed, gridY, cur + bd * 0.5f);
            }
            s.w = bw * 0.5f;
            s.d = bd * 0.5f;
            s.h = hh;
            s.tiers = irand(1, 4);
            s.phase = frand(0.0f, 6.2831853f);
            sky.push_back(s);

            cur += (alongX ? bw : bd) + gap;
        }
    };

    addSkyStrip(true,  skyZ,  -gridHalf - 80.0f, gridHalf + 80.0f);
    addSkyStrip(true,  skyZ2, -gridHalf - 80.0f, gridHalf + 80.0f);
    addSkyStrip(false, skyX,  -gridHalf - 80.0f, gridHalf + 80.0f);
    addSkyStrip(false, skyX2, -gridHalf - 80.0f, gridHalf + 80.0f);

    GLuint vaoS, vboS;
    glGenVertexArrays(1, &vaoS);
    glGenBuffers(1, &vboS);
    glBindVertexArray(vaoS);
    glBindBuffer(GL_ARRAY_BUFFER, vboS);
    glBufferData(GL_ARRAY_BUFFER, 1, nullptr, GL_STREAM_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    std::vector<float> sLines;
    sLines.reserve(900000);

    glm::vec4 sEdge(tronC.r, tronC.g, tronC.b, 0.22f);
    glm::vec4 sWall(tronC.r, tronC.g, tronC.b, 0.09f);
    glm::vec4 sSeam(tronB.r, tronB.g, tronB.b, 0.06f);

    // -----------------------------
    // main loop
    // -----------------------------
    while (!glfwWindowShouldClose(window)) {
        static double lastT = glfwGetTime();
        double nowT = glfwGetTime();
        float dt = (float)(nowT - lastT);
        if (dt < 0.0f) dt = 0.0f;
        if (dt > 0.05f) dt = 0.05f;
        lastT = nowT;

        glClearColor(0.02f, 0.02f, 0.03f, 1.0f);
        glClear(GL_COLOR_BUFFER_BIT | GL_DEPTH_BUFFER_BIT);

        // TAB toggle
        bool tabDown = glfwGetKey(window, GLFW_KEY_TAB) == GLFW_PRESS;
        if (tabDown && !gPrevTabDown) {
            gPlayerMode = !gPlayerMode;
        }
        gPrevTabDown = tabDown;

        // cursor mode switch
        static bool prevPlayerMode = false;
        if (gPlayerMode != prevPlayerMode) {
            if (gPlayerMode) {
                glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_DISABLED);
                double cx, cy;
                glfwGetCursorPos(window, &cx, &cy);
                gLastX = cx; gLastY = cy;
            } else {
                glfwSetInputMode(window, GLFW_CURSOR, GLFW_CURSOR_NORMAL);
            }
            prevPlayerMode = gPlayerMode;
        }

        // movement in FPS
        if (gPlayerMode) {
            const float speed = 12.0f;

            glm::vec3 fwd = glm::normalize(glm::vec3(std::cos(gYaw), 0.0f, std::sin(gYaw)));
            glm::vec3 right = glm::normalize(glm::vec3(-std::sin(gYaw), 0.0f, std::cos(gYaw)));

            glm::vec3 move(0.0f);
            if (glfwGetKey(window, GLFW_KEY_W) == GLFW_PRESS) move += fwd;
            if (glfwGetKey(window, GLFW_KEY_S) == GLFW_PRESS) move -= fwd;
            if (glfwGetKey(window, GLFW_KEY_D) == GLFW_PRESS) move += right;
            if (glfwGetKey(window, GLFW_KEY_A) == GLFW_PRESS) move -= right;

            float l = glm::length(move);
            if (l > 0.001f) move /= l;

            gPlayerPos += move * speed * dt;
            gPlayerPos.x = clampf(gPlayerPos.x, -gridHalf + 1.0f, gridHalf - 1.0f);
            gPlayerPos.z = clampf(gPlayerPos.z, -gridHalf + 1.0f, gridHalf - 1.0f);

            float moving = (glm::length(move) > 0.001f) ? 1.0f : 0.0f;
            gPlayerPos.y = gridY + moving * (0.06f * std::sin((float)nowT * 10.0f));
        } else {
            gPlayerPos.y = gridY;
        }

        // MVP
        float aspect = (float)gW / (float)gH;
        glm::mat4 proj = glm::perspective(glm::radians(58.0f), aspect, 0.05f, 950.0f);

        glm::vec3 camPos;
        glm::vec3 target;

        if (!gPlayerMode) {
            camPos.x = std::cos(gYaw) * std::cos(gPitch) * gDist;
            camPos.y = std::sin(gPitch) * gDist;
            camPos.z = std::sin(gYaw) * std::cos(gPitch) * gDist;
            target = glm::vec3(0, 0, 0);
        } else {
            const float eyeH = 0.70f;
            camPos = glm::vec3(gPlayerPos.x, gridY + eyeH, gPlayerPos.z);
            glm::vec3 lookDir(
                std::cos(gYaw) * std::cos(gPitch),
                std::sin(gPitch),
                std::sin(gYaw) * std::cos(gPitch)
            );
            lookDir = glm::normalize(lookDir);
            target = camPos + lookDir;
        }

        glm::mat4 view = glm::lookAt(camPos, target, glm::vec3(0, 1, 0));
        glm::mat4 mvp = proj * view;

        glUseProgram(prog);
        glUniformMatrix4fv(glGetUniformLocation(prog, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        GLint uAlphaMulLoc = glGetUniformLocation(prog, "uAlphaMul");
        glUniform1f(uAlphaMulLoc, 1.0f);

        // -------------------------------------------------
        // Depth-only prepass for occlusion (buildings block what's behind)
        // -------------------------------------------------
        bFaces.clear();

        // Use an arbitrary color; we will disable color writes for the prepass.
        const glm::vec4 faceCol(0.0f, 0.0f, 0.0f, 0.0f);

        // Skyline faces
        for (auto& s : sky) {
            float breath = 0.97f + 0.05f * std::sin((float)nowT * 0.15f + s.phase);
            Building bb;
            bb.c = s.c;
            bb.w = s.w;
            bb.d = s.d;
            bb.h0 = s.h * breath;
            bb.phase = s.phase;
            bb.tiers = s.tiers;
            emitBuildingFaces(bFaces, bb, gridY, (float)nowT, faceCol);
        }

        // Inner city faces
        for (auto& b : inner) {
            emitBuildingFaces(bFaces, b, gridY, (float)nowT, faceCol);
        }

        // Depth-only draw
        glDisable(GL_BLEND);
        glColorMask(GL_FALSE, GL_FALSE, GL_FALSE, GL_FALSE);
        glDepthMask(GL_TRUE);

        glBindVertexArray(vaoBF);
        glBindBuffer(GL_ARRAY_BUFFER, vboBF);
        glBufferData(GL_ARRAY_BUFFER, bFaces.size() * sizeof(float), bFaces.data(), GL_STREAM_DRAW);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
        glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
        glDrawArrays(GL_TRIANGLES, 0, (GLsizei)(bFaces.size() / 7));
        glBindVertexArray(0);

        glColorMask(GL_TRUE, GL_TRUE, GL_TRUE, GL_TRUE);
        glEnable(GL_BLEND);

        // draw grid (2-pass: glow + core)
        glBindVertexArray(vaoG);
        // glow pass
        glUniform1f(uAlphaMulLoc, 0.35f);
        glLineWidth(6.0f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(gridVerts.size() / 7));
        // core pass
        glUniform1f(uAlphaMulLoc, 1.00f);
        glLineWidth(1.8f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(gridVerts.size() / 7));
        glBindVertexArray(0);

        // ---- C skyline (blocky, varied, not just plain rectangles) ----
        sLines.clear();
        sLines.reserve(900000);

        for (auto& s : sky) {
            // 아주 약한 숨쉬기(너무 튀지 않게)
            float breath = 0.97f + 0.05f * std::sin((float)nowT * 0.15f + s.phase);
            Building b;
            b.c = s.c;
            b.w = s.w;
            b.d = s.d;
            b.h0 = s.h * breath;
            b.phase = s.phase;
            b.tiers = s.tiers;

            emitBuildingWalls(sLines, b, gridY, (float)nowT, sEdge, sWall, sSeam);

            // roof antenna 느낌: 꼭대기에서 2~3개의 가느다란 기둥
            if (frand(0.0f, 1.0f) > 0.65f) {
                float topH = b.h0 * 0.95f;
                glm::vec3 top = b.c + glm::vec3(0, topH, 0);
                glm::vec4 ac(tronC.r, tronC.g, tronC.b, 0.06f);
                glm::vec3 p0 = top + glm::vec3(frand(-b.w*0.25f, b.w*0.25f), 0, frand(-b.d*0.25f, b.d*0.25f));
                glm::vec3 p1 = p0 + glm::vec3(0, frand(10.0f, 35.0f), 0);
                pushLine(sLines, p0, p1, ac, ac);
            }
        }

        glBindVertexArray(vaoS);
        glBindBuffer(GL_ARRAY_BUFFER, vboS);
        glBufferData(GL_ARRAY_BUFFER, sLines.size() * sizeof(float), sLines.data(), GL_STREAM_DRAW);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
        glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
        // glow pass
        glUniform1f(uAlphaMulLoc, 0.28f);
        glLineWidth(5.0f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(sLines.size() / 7));
        // core pass
        glUniform1f(uAlphaMulLoc, 1.00f);
        glLineWidth(1.6f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(sLines.size() / 7));
        glBindVertexArray(0);

        // ---- B inner buildings (walls 느낌: 외곽+패널라인) ----
        bLines.clear();
        bLines.reserve(1200000);

        // 카메라/플레이어 근처는 살짝 강조
        for (auto& b : inner) {
            float dist2 = glm::length(glm::vec2(b.c.x - gPlayerPos.x, b.c.z - gPlayerPos.z));
            float boost = clampf(1.0f - dist2 / 120.0f, 0.0f, 1.0f);

            glm::vec4 e = bEdge; e.a = lerpf(0.20f, 0.42f, boost);
            glm::vec4 w = bWall; w.a = lerpf(0.07f, 0.16f, boost);
            glm::vec4 s = bSeam; s.a = lerpf(0.03f, 0.10f, boost);

            emitBuildingWalls(bLines, b, gridY, (float)nowT, e, w, s);
        }

        glBindVertexArray(vaoB);
        glBindBuffer(GL_ARRAY_BUFFER, vboB);
        glBufferData(GL_ARRAY_BUFFER, bLines.size() * sizeof(float), bLines.data(), GL_STREAM_DRAW);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
        glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
        // glow pass
        glUniform1f(uAlphaMulLoc, 0.30f);
        glLineWidth(5.5f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(bLines.size() / 7));
        // core pass
        glUniform1f(uAlphaMulLoc, 1.00f);
        glLineWidth(1.8f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(bLines.size() / 7));
        glBindVertexArray(0);

        // draw player point only in orbit mode
        if (!gPlayerMode) {
            float pv[7] = { gPlayerPos.x, gPlayerPos.y, gPlayerPos.z, tronC.r, tronC.g, tronC.b, 1.0f };
            glBindBuffer(GL_ARRAY_BUFFER, vboP);
            glBufferSubData(GL_ARRAY_BUFFER, 0, sizeof(pv), pv);
            glBindVertexArray(vaoP);
            glDrawArrays(GL_POINTS, 0, 1);
            glBindVertexArray(0);
        }

        glfwSwapBuffers(window);
        glfwPollEvents();
    }

    glDeleteVertexArrays(1, &vaoS);
    glDeleteBuffers(1, &vboS);
    glDeleteVertexArrays(1, &vaoB);
    glDeleteBuffers(1, &vboB);
    glDeleteVertexArrays(1, &vaoP);
    glDeleteBuffers(1, &vboP);
    glDeleteVertexArrays(1, &vaoG);
    glDeleteBuffers(1, &vboG);
    glDeleteVertexArrays(1, &vaoBF);
    glDeleteBuffers(1, &vboBF);
    glDeleteProgram(prog);

    glfwTerminate();
    return 0;
}