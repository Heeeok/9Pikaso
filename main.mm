#include <glad/glad.h>
#include <GLFW/glfw3.h>
#define GLFW_EXPOSE_NATIVE_COCOA
#include <GLFW/glfw3native.h>
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>

#include <glm/gtc/type_ptr.hpp>
#include "engFont.h"

#include <vector>
#include <random>
#include <unordered_map>
#include <algorithm>
#include <iostream>
#include <fstream>
#include <sstream>

#import <Cocoa/Cocoa.h>
#import <WebKit/WebKit.h>

#include <cmath>
#include <string>
#include <iomanip>
#include "config.h"
#include "econ_data.h"
#include "news_data.h"
#include "cluster_layout.h"
#include "bitmapFont.h"
#include <sys/stat.h>   // stat() for news.json mtime polling

// ─── WebView Country Selection Handler ───
// Receives messages from country_select.html via webkit.messageHandlers
@interface CountrySelectionHandler : NSObject <WKScriptMessageHandler>
@property (atomic) BOOL countrySelected;
@property (atomic, copy) NSString* countryId;
@property (atomic, copy) NSString* countryNameKr;
@end

@implementation CountrySelectionHandler
- (void)userContentController:(WKUserContentController *)uc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isKindOfClass:[NSDictionary class]]) {
        NSDictionary* body = (NSDictionary*)message.body;
        self.countryId = body[@"country"];
        self.countryNameKr = body[@"name_kr"];
        self.countrySelected = YES;
    }
}
@end

// ─── News Refresh Handler ───
// Receives "refreshNews" message from viewer.html refresh button
@interface RefreshNewsHandler : NSObject <WKScriptMessageHandler>
@property (atomic) BOOL refreshRequested;
@end

@implementation RefreshNewsHandler
- (void)userContentController:(WKUserContentController *)uc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    self.refreshRequested = YES;
}
@end

// ─── WKUIDelegate for JavaScript alert / confirm / prompt ───
// Without this, WKWebView silently ignores confirm() → always returns false.
@interface WebViewUIDelegate : NSObject <WKUIDelegate>
@end

@implementation WebViewUIDelegate
- (void)webView:(WKWebView *)webView
        runJavaScriptAlertPanelWithMessage:(NSString *)message
        initiatedByFrame:(WKFrameInfo *)frame
        completionHandler:(void (^)(void))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setMessageText:message];
    [alert addButtonWithTitle:@"확인"];
    [alert runModal];
    completionHandler();
}
- (void)webView:(WKWebView *)webView
        runJavaScriptConfirmPanelWithMessage:(NSString *)message
        initiatedByFrame:(WKFrameInfo *)frame
        completionHandler:(void (^)(BOOL))completionHandler {
    NSAlert *alert = [[NSAlert alloc] init];
    [alert setMessageText:message];
    [alert addButtonWithTitle:@"확인"];
    [alert addButtonWithTitle:@"취소"];
    [alert setAlertStyle:NSAlertStyleInformational];
    NSModalResponse response = [alert runModal];
    completionHandler(response == NSAlertFirstButtonReturn);
}
@end

// ─── Detail Viewer Handler ───
// Receives node/category click from viewer.html
@interface DetailNavHandler : NSObject <WKScriptMessageHandler>
@property (atomic) BOOL navPending;
@property (atomic, copy) NSString* navId;   // node or category id
@end

@implementation DetailNavHandler
- (void)userContentController:(WKUserContentController *)uc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isKindOfClass:[NSString class]]) {
        self.navId = (NSString*)message.body;
        self.navPending = YES;
    }
}
@end

// ─── Settings Panel Handler ───
// Receives settings changes from settings.html
@interface SettingsUpdateHandler : NSObject <WKScriptMessageHandler>
@property (atomic) BOOL updatePending;
@property (atomic, copy) NSString* settingsJSON;
@end

@implementation SettingsUpdateHandler
- (void)userContentController:(WKUserContentController *)uc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isKindOfClass:[NSString class]]) {
        self.settingsJSON = (NSString*)message.body;
        self.updatePending = YES;
    }
}
@end

// ─── Debug Panel handler ───
@interface DebugActionHandler : NSObject <WKScriptMessageHandler>
@property (atomic) BOOL actionPending;
@property (atomic, copy) NSString* actionJSON;
@end

@implementation DebugActionHandler
- (void)userContentController:(WKUserContentController *)uc
      didReceiveScriptMessage:(WKScriptMessage *)message {
    if ([message.body isKindOfClass:[NSString class]]) {
        self.actionJSON = (NSString*)message.body;
        self.actionPending = YES;
    }
}
@end

// Global WebView state
static bool gWebViewVisible = true;
static bool gSettingsVisible = false;
static bool gDebugVisible = false;

// ─── News auto-update global state ───
static NewsData gNews;                    // news data (reloaded in-place)
static bool     gNewsRefreshing = false;  // NSTask fetch in progress
static const double kNewsInterval = 1800.0; // 30-minute auto-refresh
static float gSceneFadeIn = 0.0f;  // 0..1, fades economy scene in after webview removal
static bool gReturnToMap = false;  // Set by 'M' key to show map again
static bool gUseBitmapFont = true; // true = bitmap (readable), false = line-stroke (original)

// Detail viewer panel (right-side split)
static bool gDetailVisible = false;
static bool gDetailClose   = false;

static PikasoConfig gCfg;

// Strip non-ASCII characters (Korean etc.) from text for 3D line-font rendering.
// Keeps only printable ASCII (0x20..0x7E). Cleans up artifacts from removal.
static std::string asciiOnly(const std::string& s) {
    std::string raw;
    raw.reserve(s.size());
    for (size_t i = 0; i < s.size(); ) {
        unsigned char ch = (unsigned char)s[i];
        if (ch >= 0x20 && ch <= 0x7E) {
            raw += (char)ch;
            i++;
        } else if (ch >= 0xC0) {
            // UTF-8 multi-byte: skip the whole sequence, insert single space
            raw += ' ';
            if (ch < 0xE0) i += 2;
            else if (ch < 0xF0) i += 3;
            else i += 4;
        } else {
            i++; // skip continuation bytes or control chars
        }
    }
    // Collapse multiple spaces to one
    std::string out;
    out.reserve(raw.size());
    bool prevSpace = false;
    for (char c : raw) {
        if (c == ' ') {
            if (!prevSpace) out += ' ';
            prevSpace = true;
        } else {
            out += c;
            prevSpace = false;
        }
    }
    // Remove empty parens: "()", "( )", "/ /" etc.
    auto cleanPattern = [](std::string& str, const std::string& pat, const std::string& rep) {
        size_t pos;
        while ((pos = str.find(pat)) != std::string::npos)
            str.replace(pos, pat.size(), rep);
    };
    cleanPattern(out, "( )", "");
    cleanPattern(out, "()", "");
    cleanPattern(out, "/ /", "/");
    // Trim leading/trailing spaces
    while (!out.empty() && out.front() == ' ') out.erase(out.begin());
    while (!out.empty() && out.back() == ' ') out.pop_back();
    // Convert to uppercase for TRON aesthetic
    for (char& c : out) c = (char)std::toupper((unsigned char)c);
    return out;
}


static inline float clampf(float v,float lo,float hi){ return v<lo?lo:(v>hi?hi:v); }
static inline int clampi(int v,int lo,int hi){ return v<lo?lo:(v>hi?hi:v); }

// -----------------------------
// RNG helpers (used everywhere)
// -----------------------------
static std::mt19937 rng((uint32_t)std::random_device{}());
static inline float frand(){ static std::uniform_real_distribution<float> U(0.f,1.f); return U(rng); }
static inline float frand(float a,float b){ std::uniform_real_distribution<float> U(a,b); return U(rng); }

// -----------------------------
// Mouse-driven orbit camera
// -----------------------------
static int gW = 1000, gH = 800;
static float gYaw = 0.45f;
static float gPitch = 0.25f;
static float gDist = 14.0f;
static bool gDragging = false;
static double gLastX = 0.0, gLastY = 0.0;

// Click detection (distinguish click vs drag)
static bool   gClickPending = false;
static double gClickX = 0.0, gClickY = 0.0;
static double gPressX = 0.0, gPressY = 0.0;

// View mode: 0 = TOP  (camera above, yaw spin, nodes on XZ plane)
//            1 = SIDE (camera at eye-level, yaw spin)
//            2 = PERP (camera orbit rotated 90° — orbits in XY plane, disc flips l ↔ O)
static int   gViewMode    = 0;
static bool  gShowHUD     = true;    // toggle HUD overlay (zoom + mode text)
static bool  gSkipIntroWave = false; // skip initial wave animation on cluster load
static bool  gBlockDebugColor = false; // debug: show ref=white, cross=orange
static bool  gOutReady = false;       // outlands generated?
static float gOutErr[4] = {0.05f, 0.07f, 0.04f, 0.06f};

// Free camera mode (WASD + Space/Ctrl)
static bool  gFreeCam = false;
static glm::vec3 gFreeCamPos(0.0f, 8.0f, -30.0f);
static float gFreeCamYaw   = 0.0f;
static float gFreeCamPitch = 0.0f;
static float gFreeCamSpeed = 50.0f;

static float gPitchTarget = 0.25f;   // smooth pitch lerp goal
static float gPitchSide   = 0.25f;   // remembered side-orbit pitch

// Camera/zoom thresholds now come from gCfg (config.json)
// Access: gCfg.maxDist, gCfg.exitFocusDist, gCfg.motherZoom
static float gMotherBlend = 0.0f;       // 0..1 dissolve

// Focused node camera state
static int gFocusIdx = -1;

// Camera target (what the camera looks at)
static glm::vec3 gFocusTarget(0.0f);
static glm::vec3 gDefaultTarget(0.0f);  // reset target (midpoint if news exists)

// Smooth fly-to transition state
static bool gFlyActive = false;
static float gFlyT = 1.0f;
static float gFlyDur = 0.85f; // seconds
static glm::vec3 gFlyStartTarget(0.0f);
static glm::vec3 gFlyGoalTarget(0.0f);
static float gFlyStartDist = 14.0f;
static float gFlyGoalDist  = 14.0f;
// Yaw/Pitch interpolation for view presets
static float gFlyStartYaw   = 0.0f;
static float gFlyGoalYaw    = 0.0f;
static float gFlyStartPitch = 0.0f;
static float gFlyGoalPitch  = 0.0f;
static bool  gFlyInterpolateCam = false; // true when preset fly-to includes yaw/pitch

static inline void clearFocus(){
    gFocusIdx = -1;
    gFlyActive = false;
    gFlyT = 1.0f;
    gFocusTarget = gDefaultTarget;
    // after an auto-reset via zoom-out, ensure next click is not ignored
    gDragging = false;
    // Clear web viewer IPC
    std::ofstream fout("focused_node.json");
    if (fout.is_open()) fout << "{\"id\":null}";
}

// Cluster ID lookup table (populated in main() after gClusters init)
static std::vector<std::string> gClusterIds;

// Write focused_node.json with cluster type string
static inline void writeFocusedIPC(const std::string& id, int catIdx, int brIdx, int clusterIdx) {
    std::ofstream fout("focused_node.json");
    if (fout.is_open()) {
        std::string clType = (clusterIdx >= 0 && clusterIdx < (int)gClusterIds.size())
                             ? gClusterIds[(size_t)clusterIdx] : "unknown";
        fout << "{\"id\":\"" << id << "\","
             << "\"categoryIdx\":" << catIdx << ","
             << "\"branchIdx\":" << brIdx << ","
             << "\"clusterIdx\":" << clusterIdx << ","
             << "\"type\":\"" << clType << "\"}";
    }
}

static inline float easeInOut(float t){
    // 0..1 -> accel to vmax -> brake (cosine S-curve)
    t = clampf(t, 0.0f, 1.0f);
    return 0.5f - 0.5f * std::cos(3.1415926535f * t);
}

static void framebuffer_size_callback(GLFWwindow*, int w, int h) {
    gW = std::max(1, w);
    gH = std::max(1, h);
    glViewport(0, 0, gW, gH);
}

static void mouse_button_callback(GLFWwindow* win, int button, int action, int /*mods*/) {
    if (button != GLFW_MOUSE_BUTTON_LEFT) return;

    if (action == GLFW_PRESS) {
        gDragging = true;
        glfwGetCursorPos(win, &gLastX, &gLastY);
        gPressX = gLastX;
        gPressY = gLastY;
    } else if (action == GLFW_RELEASE) {
        // Stop dragging
        gDragging = false;

        // Treat as click if mouse didn't move much
        double rx, ry;
        glfwGetCursorPos(win, &rx, &ry);
        double dx = rx - gPressX;
        double dy = ry - gPressY;
        double dist2 = dx*dx + dy*dy;

        if (dist2 <= 16.0) { // <= 4px
            gClickPending = true;
            gClickX = rx;
            gClickY = ry;
        }
    }
}

static void cursor_pos_callback(GLFWwindow* /*win*/, double x, double y) {
    if (!gDragging) return;
    double dx = x - gLastX;
    double dy = y - gLastY;
    gLastX = x;
    gLastY = y;

    if (gFreeCam) {
        gFreeCamYaw   += (float)dx * 0.003f;
        gFreeCamPitch -= (float)dy * 0.003f;
        gFreeCamPitch  = clampf(gFreeCamPitch, -1.5f, 1.5f);
        return;
    }

    gYaw += (float)dx * 0.005f;
    // Both modes allow pitch drag; mode 1 just won't sway after release
    gPitch += (float)dy * 0.005f;
    gPitch = clampf(gPitch, -1.2f, 1.2f);
    gPitchSide   = gPitch;
    gPitchTarget = gPitch;  // lock to dragged position in both modes
}

static bool gPresetSavePending = false;
static std::string gPresetSaveKey;

static void key_callback(GLFWwindow* /*win*/, int key, int /*scancode*/, int action, int mods) {
    if (action != GLFW_PRESS) return;
    if (key == GLFW_KEY_ESCAPE) {
        if (gDebugVisible) gDebugVisible = false;
        else if (gSettingsVisible) gSettingsVisible = false;
        else if (gDetailVisible) gDetailClose = true;
    }
    // Backtick (grave accent) → debug panel toggle
    if (key == GLFW_KEY_GRAVE_ACCENT) {
        gDebugVisible = !gDebugVisible;
        std::cout << "[Debug] Panel " << (gDebugVisible ? "opened" : "closed") << std::endl;
    }
    if (key == GLFW_KEY_M) {
        gReturnToMap = true;  // handled in render loop where webView is accessible
    }
    if (key == GLFW_KEY_F) {
        gUseBitmapFont = !gUseBitmapFont;
        std::cout << "[Font] " << (gUseBitmapFont ? "Bitmap (Menlo)" : "Line-stroke") << std::endl;
    }
    if (key == GLFW_KEY_V) {
        gViewMode = (gViewMode + 1) % 3;    // cycle: TOP(0) → SIDE(1) → PERP(2) → TOP
        if (gViewMode == 0) {
            // TOP: camera goes back above nodes
            gPitchTarget = gCfg.initPitch;
            gPitchSide   = gPitchTarget;
        } else if (gViewMode == 1) {
            // SIDE: camera drops to eye-level
            gPitchTarget = 0.0f;
            gPitchSide   = 0.0f;
        } else {
            // PERP: scene stands upright, camera orbits horizontally at eye-level
            gPitchTarget = 0.0f;
            gPitchSide   = 0.0f;
        }
    }

    // View presets: 1-4 = load, Shift+1-4 = save
    if (key >= GLFW_KEY_1 && key <= GLFW_KEY_4) {
        std::string presetKey = std::to_string(key - GLFW_KEY_0);

        if (mods & GLFW_MOD_SHIFT) {
            // Save current camera state to preset
            gPresetSavePending = true;
            gPresetSaveKey = presetKey;
            std::cout << "[Preset] Saving current view to slot " << presetKey << std::endl;
        } else {
            // Load preset
            auto it = gCfg.viewPresets.find(presetKey);
            if (it != gCfg.viewPresets.end()) {
                const auto& vp = it->second;
                // Start fly-to with yaw/pitch interpolation
                gFlyActive = true;
                gFlyT = 0.0f;
                gFlyInterpolateCam = true;
                gFlyStartTarget = gFocusTarget;
                gFlyGoalTarget  = gDefaultTarget;
                gFlyStartDist   = gDist;
                gFlyGoalDist    = vp.dist;
                gFlyStartYaw    = gYaw;
                gFlyGoalYaw     = vp.yaw;
                gFlyStartPitch  = gPitch;
                gFlyGoalPitch   = vp.pitch;
                gViewMode       = vp.viewMode;
                clearFocus();
                std::cout << "[Preset] Loading slot " << presetKey
                          << " (" << vp.note << ")" << std::endl;
            } else {
                std::cout << "[Preset] Slot " << presetKey << " is empty" << std::endl;
            }
        }
    }

    // Settings panel toggle: comma key
    if (key == GLFW_KEY_COMMA) {
        gSettingsVisible = !gSettingsVisible;
        std::cout << "[Settings] Panel " << (gSettingsVisible ? "opened" : "closed") << std::endl;
    }
}

static void scroll_callback(GLFWwindow* /*win*/, double /*xoff*/, double yoff) {
    float delta = (float)yoff * 0.6f;
    if(gFlyActive){
        gFlyGoalDist = clampf(gFlyGoalDist - delta, 0.15f, gCfg.maxDist);
        // If user zooms out far enough during a fly, exit focus mode.
        if(gFlyGoalDist >= gCfg.exitFocusDist - 1e-4f){
            clearFocus();
            // keep the current zoom level (already large), but clamp to max
            gDist = clampf(gFlyGoalDist, 0.15f, gCfg.maxDist);
        }
    } else {
        gDist = clampf(gDist - delta, 0.15f, gCfg.maxDist);
        // If user zooms out far enough, exit focus mode.
        if(gDist >= gCfg.exitFocusDist - 1e-4f){
            clearFocus();
            gDist = clampf(gDist, 0.15f, gCfg.maxDist);
        }
    }
}

// -----------------------------
// Minimal shader utilities (OpenGL 3.3 core needs shaders)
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
layout (location = 2) in float aSize;  // score-based size multiplier (default 1.0)
uniform mat4  uMVP;
uniform vec3  uCamPos;
uniform float uFogDensity;
// ─── Height fog ───
uniform float uFogFloor;        // Y level of maximum fog (default -12.0)
uniform float uHeightFogDensity; // vertical thinning rate (default 0.08)
uniform float uHeightFogStrength; // max opacity at floor (default 0.6)
// ─── News wave animation ───
uniform float uWaveT;      // -1 = inactive; 0+ = elapsed seconds
uniform vec3  uWaveOrig;   // wave origin (news center world-pos)
uniform float uWaveSpeed;  // wave front expansion speed (units/sec)
out vec4 vCol;
out float vFog;
void main(){
    gl_Position = uMVP * vec4(aPos, 1.0);
    vCol = aCol;
    float d = length(aPos - uCamPos);
    float distFog = exp(-uFogDensity * d);
    // Height fog: dense near floor, thins upward
    float heightAbove = max(aPos.y - uFogFloor, 0.0);
    float heightFog = 1.0 - uHeightFogStrength * exp(-heightAbove * uHeightFogDensity);
    vFog = distFog * heightFog;
    float w = max(gl_Position.w, 0.001);
    float sizeMul = max(aSize, 0.1);  // clamp to prevent zero
    gl_PointSize = clamp(40.0 / w, 2.0, 80.0) * sizeMul;

    // Photon-collision wave emanating from news center
    if (uWaveT >= 0.0) {
        float dist = length(aPos - uWaveOrig);
        // Gate to news cluster (origin is at ~15,0,0; econ cluster is >=10 units away)
        if (dist < 13.0) {
            float front = uWaveT * uWaveSpeed;
            float prox  = 1.0 - clamp(abs(dist - front) / 2.0, 0.0, 1.0);
            float fade  = 1.0 - smoothstep(0.0, 3.5, uWaveT);
            float glow  = prox * fade;
            vCol = vec4(min(vCol.rgb + vec3(glow * 1.5), vec3(1.0)), vCol.a);
            gl_PointSize *= (1.0 + glow * 1.0);
        }
    }
}
)";

static const char* kFS = R"(
#version 330 core
in vec4 vCol;
in float vFog;
out vec4 FragColor;
void main(){
    // Lines are subtle connectors — dim them relative to emissive nodes
    FragColor = vec4(vCol.rgb * 0.7, vCol.a * vFog * 0.6);
}
)";

static const char* kFS_POINTS = R"(
#version 330 core
in vec4 vCol;
in float vFog;
out vec4 FragColor;
void main(){
    vec2 p = gl_PointCoord * 2.0 - 1.0;
    float r = length(p);
    float core = smoothstep(0.28, 0.08, r);
    float halo = smoothstep(0.90, 0.22, r);
    float emissive = core * 2.0 + halo * 0.15;
    vec3  col = vCol.rgb * emissive;
    float alpha = halo * 0.45 * vCol.a * vFog;
    FragColor = vec4(col, alpha);
}
)";

// --- Grid floor shader (Outlands — sparse energy, pulse from distant city) ---
static const char* kVS_GRID = R"(
#version 330 core
layout (location = 0) in vec3 aPos;
uniform mat4 uMVP;
out vec3 vWorldPos;
void main(){
    vWorldPos = aPos;
    gl_Position = uMVP * vec4(aPos, 1.0);
}
)";

static const char* kFS_GRID = R"(
#version 330 core
in vec3 vWorldPos;
out vec4 FragColor;
uniform vec3  uCamPos;
uniform float uTime;
uniform float uLightningFlash;   // 0..1 flash brightness from CPU
uniform int   uClusterCount;
uniform vec3  uClusterCenters[8]; // max 8 clusters
uniform vec3  uCityDir;           // normalized direction to distant city
// ─── Height fog ───
uniform float uFogFloor;          // Y level of maximum fog (default -12.0)
uniform float uHeightFogDensity;  // vertical thinning rate (default 0.08)
uniform float uHeightFogStrength; // max opacity at floor (default 0.6)

void main(){
    vec2 wp = vWorldPos.xz;
    float distCam = length(wp - uCamPos.xz);

    // ── Distance fog (depth cue, not screen wash) ──
    float distFog = exp(-distCam * 0.014);
    // ── Height fog: grid is at floor level, so gets dense ground fog ──
    float heightAbove = max(vWorldPos.y - uFogFloor, 0.0);
    float heightFog = 1.0 - uHeightFogStrength * exp(-heightAbove * uHeightFogDensity);
    float fog = distFog * heightFog;

    // ── Grid lines ──
    vec2 coord = wp;
    vec2 gridMinor = abs(fract(coord) - 0.5);
    vec2 gridMajor = abs(fract(coord / 5.0) - 0.5);
    vec2 gridSuper = abs(fract(coord / 20.0) - 0.5);

    float dg = fwidth(gridMinor.x);
    float dm = fwidth(gridMajor.x);
    float ds = fwidth(gridSuper.x);

    float lineMinor = 1.0 - smoothstep(0.0, dg * 1.5, min(gridMinor.x, gridMinor.y));
    float lineMajor = 1.0 - smoothstep(0.0, dm * 1.5, min(gridMajor.x, gridMajor.y));
    float lineSuper = 1.0 - smoothstep(0.0, ds * 2.0, min(gridSuper.x, gridSuper.y));

    // Outlands: very dim minor, dim major, visible super
    float line = max(max(lineMinor * 0.04, lineMajor * 0.12), lineSuper * 0.25);

    // ── Energy pulse waves (travelling from city direction) ──
    float pulsePhase = dot(wp, uCityDir.xz) * 0.08 + uTime * 0.6;
    float pulse = 0.5 + 0.5 * sin(pulsePhase);
    pulse = pulse * pulse;
    float pulseBoost = pulse * 0.08 * fog;

    // ── City light pollution (subtle directional tint, NOT screen-filling) ──
    vec2 dirToCity = normalize(uCityDir.xz);
    float dotCity = dot(normalize(wp - uCamPos.xz + vec2(0.001)), dirToCity);
    dotCity = max(dotCity, 0.0);
    float cityDist = max(dot(wp, dirToCity), 0.0);
    // Very subdued — distant only, tight directional focus
    float cityGlow = dotCity * dotCity * dotCity * smoothstep(20.0, 80.0, cityDist) * 0.04;
    float cityHaze = dotCity * dotCity * 0.015 * smoothstep(10.0, 60.0, cityDist);
    float cityLineBoost = dotCity * smoothstep(30.0, 100.0, cityDist) * 0.08;

    // ── Cluster proximity glow (brighter near cluster centers) ──
    float clusterGlow = 0.0;
    for (int i = 0; i < uClusterCount; i++) {
        float dc = length(wp - uClusterCenters[i].xz);
        clusterGlow += exp(-dc * 0.12) * 0.15;
    }
    clusterGlow = min(clusterGlow, 0.3);

    // ── Lightning flash response ──
    float flashBoost = uLightningFlash * 0.15;

    // ── Final composite ──
    float gridIntensity = line * (1.0 + cityLineBoost);
    float intensity = (gridIntensity + pulseBoost + clusterGlow + flashBoost) * fog;
    // City glow fades with distance — NOT a screen-wide wash
    float cityTotal = (cityGlow + cityHaze) * exp(-distCam * 0.012);

    vec3 tronCyan   = vec3(0.08, 0.75, 0.95);
    vec3 tronDim    = vec3(0.02, 0.05, 0.08);
    vec3 cityColor  = vec3(0.02, 0.08, 0.12);
    vec3 col = mix(tronDim, tronCyan, clamp(intensity * 3.0, 0.0, 1.0));
    col += cityColor * cityTotal;

    float totalAlpha = max(intensity, cityTotal);
    FragColor = vec4(col, totalAlpha);
}
)";

// --- Sky Glow shader (distant city light pollution in the sky) ---
static const char* kVS_SKYGLOW = R"(
#version 330 core
layout (location = 0) in vec2 aPos;   // fullscreen quad in NDC [-1,1]
out vec2 vUV;                         // UV [0,1]
void main(){
    vUV = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.9999, 1.0); // behind everything
}
)";

static const char* kFS_SKYGLOW = R"(
#version 330 core
in vec2 vUV;
out vec4 FragColor;
uniform mat4  uInvVP;       // inverse(proj * view) to reconstruct view ray
uniform vec3  uCityDirW;    // world-space direction to city (normalized)
uniform float uTime;
uniform float uLightningFlash;

void main(){
    // Reconstruct world-space view ray from NDC
    vec4 clipPos = vec4(vUV * 2.0 - 1.0, 1.0, 1.0);
    vec4 worldPos4 = uInvVP * clipPos;
    vec3 viewDir = normalize(worldPos4.xyz / worldPos4.w);

    // Horizontal direction alignment to city (ignore Y for azimuth)
    vec3 viewH = normalize(vec3(viewDir.x, 0.0, viewDir.z));
    vec3 cityH = normalize(vec3(uCityDirW.x, 0.0, uCityDirW.z));
    float azimuth = dot(viewH, cityH);    // 1 = looking at city, -1 = away
    azimuth = max(azimuth, 0.0);

    // Elevation: how close to horizon (viewDir.y ~ 0)
    float elev = viewDir.y;  // positive = above horizon, negative = below

    // ── Main city glow: VERY subtle light-pollution hint near horizon ──
    float horizonBand = exp(-elev * elev * 12.0);  // tight gaussian around horizon
    float upperGlow = exp(-max(elev, 0.0) * 4.0) * 0.08;  // barely visible above
    float belowBoost = exp(-max(-elev, 0.0) * 6.0) * 0.05;

    // Strong directional focus — only visible when looking toward city
    float dirFocus = azimuth * azimuth * azimuth;  // cubic = tight
    float dirBroad = max(azimuth - 0.3, 0.0) * 1.0;

    // Very low intensity — this is ambient, NOT a light source
    float glow = (horizonBand * 0.04 + upperGlow + belowBoost)
                 * (dirFocus * 0.9 + dirBroad * 0.1);

    // Subtle pulsation
    float breathe = 0.95 + 0.05 * sin(uTime * 0.4);
    glow *= breathe;

    // Lightning flash
    glow += uLightningFlash * 0.015 * horizonBand;

    float totalGlow = glow;

    // Color: deep cyan-teal
    vec3 horizonCol = vec3(0.03, 0.08, 0.10);
    vec3 upperCol   = vec3(0.01, 0.04, 0.06);
    vec3 col = mix(horizonCol, upperCol, clamp(elev * 3.0, 0.0, 1.0));

    // Clamp low — sky should NOT bloom
    totalGlow = min(totalGlow, 0.07);

    FragColor = vec4(col * totalGlow, totalGlow);
}
)";

// --- Lightning bolt shader (simple colored lines) ---
static const char* kVS_BOLT = R"(
#version 330 core
layout (location = 0) in vec3 aPos;
layout (location = 1) in vec4 aCol;
uniform mat4 uMVP;
out vec4 vCol;
void main(){
    gl_Position = uMVP * vec4(aPos, 1.0);
    vCol = aCol;
}
)";
static const char* kFS_BOLT = R"(
#version 330 core
in vec4 vCol;
out vec4 FragColor;
void main(){
    FragColor = vCol;
}
)";


// ═══════════════════════════════════════════════════════════════
// POST-PROCESSING SHADERS (HDR pipeline)
// ═══════════════════════════════════════════════════════════════

// Shared fullscreen vertex shader (used by all post-process passes)
static const char* kVS_POST = R"(
#version 330 core
layout (location = 0) in vec2 aPos;
out vec2 vUV;
void main(){
    vUV = aPos * 0.5 + 0.5;
    gl_Position = vec4(aPos, 0.0, 1.0);
}
)";

// --- Tone Mapping + Bloom Composite + Gamma ---
static const char* kFS_COMPOSITE = R"(
#version 330 core
in vec2 vUV;
out vec4 FragColor;
uniform sampler2D uScene;       // HDR scene
uniform sampler2D uBloom;       // blurred bloom
uniform float uExposure;        // HDR exposure (default 1.0)
uniform float uBloomIntensity;  // bloom mix strength (default 0.3)

vec3 ACESFilm(vec3 x) {
    // ACES Filmic Tone Mapping Curve (Stephen Hill fit)
    float a = 2.51;
    float b = 0.03;
    float c = 2.43;
    float d = 0.59;
    float e = 0.14;
    return clamp((x*(a*x+b))/(x*(c*x+d)+e), 0.0, 1.0);
}

void main(){
    vec3 hdr = texture(uScene, vUV).rgb;
    vec3 bloom = texture(uBloom, vUV).rgb;

    // Combine scene + bloom
    vec3 combined = hdr + bloom * uBloomIntensity;

    // Exposure
    combined *= uExposure;

    // ACES tone mapping
    vec3 mapped = ACESFilm(combined);

    // Gamma correction
    mapped = pow(mapped, vec3(1.0 / 2.2));

    FragColor = vec4(mapped, 1.0);
}
)";

// --- Bright-Pass extraction (for bloom) ---
static const char* kFS_BRIGHTPASS = R"(
#version 330 core
in vec2 vUV;
out vec4 FragColor;
uniform sampler2D uHDR;
uniform float uThreshold;   // brightness threshold (default 0.8)

void main(){
    vec3 c = texture(uHDR, vUV).rgb;
    float brightness = dot(c, vec3(0.2126, 0.7152, 0.0722));
    // Soft knee extraction
    float contrib = smoothstep(uThreshold, uThreshold + 0.5, brightness);
    FragColor = vec4(c * contrib, 1.0);
}
)";

// --- Gaussian Blur (separable, 9-tap) ---
static const char* kFS_BLUR = R"(
#version 330 core
in vec2 vUV;
out vec4 FragColor;
uniform sampler2D uTex;
uniform vec2 uDirection;  // (1,0) for horizontal, (0,1) for vertical

void main(){
    vec2 texelSize = 1.0 / vec2(textureSize(uTex, 0));
    vec2 off = uDirection * texelSize;

    // 9-tap Gaussian weights
    float w0 = 0.227027;
    float w1 = 0.1945946;
    float w2 = 0.1216216;
    float w3 = 0.054054;
    float w4 = 0.016216;

    vec3 result = texture(uTex, vUV).rgb * w0;
    result += texture(uTex, vUV + off * 1.0).rgb * w1;
    result += texture(uTex, vUV - off * 1.0).rgb * w1;
    result += texture(uTex, vUV + off * 2.0).rgb * w2;
    result += texture(uTex, vUV - off * 2.0).rgb * w2;
    result += texture(uTex, vUV + off * 3.0).rgb * w3;
    result += texture(uTex, vUV - off * 3.0).rgb * w3;
    result += texture(uTex, vUV + off * 4.0).rgb * w4;
    result += texture(uTex, vUV - off * 4.0).rgb * w4;

    FragColor = vec4(result, 1.0);
}
)";

// --- FXAA 3.11 Quality (simplified for GLSL 330) ---
static const char* kFS_FXAA = R"(
#version 330 core
in vec2 vUV;
out vec4 FragColor;
uniform sampler2D uTex;
uniform vec2 uTexelSize;  // 1.0 / resolution

#define FXAA_EDGE_THRESHOLD     (1.0/8.0)
#define FXAA_EDGE_THRESHOLD_MIN (1.0/24.0)
#define FXAA_SUBPIX_TRIM        (1.0/4.0)
#define FXAA_SUBPIX_CAP         (3.0/4.0)
#define FXAA_SEARCH_STEPS       6

float luma(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

void main(){
    vec2 ts = uTexelSize;

    // Sample neighbours
    vec3 rgbN  = texture(uTex, vUV + vec2( 0, -1) * ts).rgb;
    vec3 rgbW  = texture(uTex, vUV + vec2(-1,  0) * ts).rgb;
    vec3 rgbM  = texture(uTex, vUV).rgb;
    vec3 rgbE  = texture(uTex, vUV + vec2( 1,  0) * ts).rgb;
    vec3 rgbS  = texture(uTex, vUV + vec2( 0,  1) * ts).rgb;

    float lumaN = luma(rgbN);
    float lumaW = luma(rgbW);
    float lumaM = luma(rgbM);
    float lumaE = luma(rgbE);
    float lumaS = luma(rgbS);

    float rangeMin = min(lumaM, min(min(lumaN, lumaW), min(lumaS, lumaE)));
    float rangeMax = max(lumaM, max(max(lumaN, lumaW), max(lumaS, lumaE)));
    float range = rangeMax - rangeMin;

    // Early exit if contrast too low
    if (range < max(FXAA_EDGE_THRESHOLD_MIN, rangeMax * FXAA_EDGE_THRESHOLD)) {
        FragColor = vec4(rgbM, 1.0);
        return;
    }

    // Sub-pixel aliasing
    vec3 rgbNW = texture(uTex, vUV + vec2(-1, -1) * ts).rgb;
    vec3 rgbNE = texture(uTex, vUV + vec2( 1, -1) * ts).rgb;
    vec3 rgbSW = texture(uTex, vUV + vec2(-1,  1) * ts).rgb;
    vec3 rgbSE = texture(uTex, vUV + vec2( 1,  1) * ts).rgb;

    float lumaNW = luma(rgbNW);
    float lumaNE = luma(rgbNE);
    float lumaSW = luma(rgbSW);
    float lumaSE = luma(rgbSE);

    float lumaAvg = (lumaN + lumaW + lumaE + lumaS) * 0.25;
    float subpix = abs(lumaAvg - lumaM);
    subpix = clamp(subpix / range, 0.0, 1.0);
    subpix = smoothstep(0.0, 1.0, subpix);
    subpix = subpix * subpix * FXAA_SUBPIX_CAP;

    // Edge detection direction
    float edgeH = abs(lumaNW + lumaN * 2.0 + lumaNE - lumaSW - lumaS * 2.0 - lumaSE);
    float edgeV = abs(lumaNW + lumaW * 2.0 + lumaSW - lumaNE - lumaE * 2.0 - lumaSE);
    bool horzEdge = edgeH >= edgeV;

    float luma1 = horzEdge ? lumaN : lumaW;
    float luma2 = horzEdge ? lumaS : lumaE;
    float grad1 = abs(luma1 - lumaM);
    float grad2 = abs(luma2 - lumaM);

    float stepLen = horzEdge ? ts.y : ts.x;
    float lumaLocal;
    if (grad1 >= grad2) {
        stepLen = -stepLen;
        lumaLocal = luma1;
    } else {
        lumaLocal = luma2;
    }

    vec2 posN = vUV;
    if (horzEdge) posN.y += stepLen * 0.5;
    else          posN.x += stepLen * 0.5;

    vec2 offNP = horzEdge ? vec2(ts.x, 0.0) : vec2(0.0, ts.y);

    vec2 posP = posN + offNP;
    vec2 posM = posN - offNP;

    float lumaEndP = luma(texture(uTex, posP).rgb) - lumaLocal;
    float lumaEndN = luma(texture(uTex, posM).rgb) - lumaLocal;
    bool doneP = abs(lumaEndP) >= grad1 * 0.5;
    bool doneN = abs(lumaEndN) >= grad1 * 0.5;

    for (int i = 0; i < FXAA_SEARCH_STEPS; i++) {
        if (!doneP) { posP += offNP; lumaEndP = luma(texture(uTex, posP).rgb) - lumaLocal; doneP = abs(lumaEndP) >= grad1 * 0.5; }
        if (!doneN) { posM -= offNP; lumaEndN = luma(texture(uTex, posM).rgb) - lumaLocal; doneN = abs(lumaEndN) >= grad1 * 0.5; }
        if (doneP && doneN) break;
    }

    float distP = horzEdge ? (posP.x - vUV.x) : (posP.y - vUV.y);
    float distN = horzEdge ? (vUV.x - posM.x) : (vUV.y - posM.y);
    float spanLen = distP + distN;
    float pixOff = (-distN / spanLen + 0.5) * stepLen;

    vec2 finalUV = vUV;
    if (horzEdge) finalUV.y += pixOff;
    else          finalUV.x += pixOff;

    vec3 rgbF = texture(uTex, finalUV).rgb;
    vec3 rgbL = mix(rgbM, (rgbN+rgbW+rgbE+rgbS+rgbNW+rgbNE+rgbSW+rgbSE) * 0.125, subpix);

    FragColor = vec4(mix(rgbF, rgbL, subpix), 1.0);
}
)";

// ═══════════════════════════════════════════════════════════════
// FBO Helper
// ═══════════════════════════════════════════════════════════════
struct FBOAttachment {
    GLuint fbo = 0, colorTex = 0, depthRBO = 0;
    int w = 0, h = 0;
};

static FBOAttachment createFBO(int w, int h, GLenum internalFmt, bool depth) {
    FBOAttachment a;
    a.w = w; a.h = h;
    glGenFramebuffers(1, &a.fbo);
    glBindFramebuffer(GL_FRAMEBUFFER, a.fbo);
    // Color texture
    glGenTextures(1, &a.colorTex);
    glBindTexture(GL_TEXTURE_2D, a.colorTex);
    glTexImage2D(GL_TEXTURE_2D, 0, (GLint)internalFmt, w, h, 0, GL_RGBA,
                 (internalFmt == GL_RGBA16F || internalFmt == GL_RGBA32F) ? GL_FLOAT : GL_UNSIGNED_BYTE,
                 nullptr);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
    glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
    glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, a.colorTex, 0);
    if (depth) {
        glGenRenderbuffers(1, &a.depthRBO);
        glBindRenderbuffer(GL_RENDERBUFFER, a.depthRBO);
        glRenderbufferStorage(GL_RENDERBUFFER, GL_DEPTH24_STENCIL8, w, h);
        glFramebufferRenderbuffer(GL_FRAMEBUFFER, GL_DEPTH_STENCIL_ATTACHMENT,
                                  GL_RENDERBUFFER, a.depthRBO);
    }
    GLenum status = glCheckFramebufferStatus(GL_FRAMEBUFFER);
    if (status != GL_FRAMEBUFFER_COMPLETE)
        std::cerr << "[FBO] Incomplete framebuffer: 0x" << std::hex << status << std::dec << "\n";
    glBindFramebuffer(GL_FRAMEBUFFER, 0);
    return a;
}

static void destroyFBO(FBOAttachment& a) {
    if (a.colorTex) glDeleteTextures(1, &a.colorTex);
    if (a.depthRBO) glDeleteRenderbuffers(1, &a.depthRBO);
    if (a.fbo) glDeleteFramebuffers(1, &a.fbo);
    a = {};
}

// -----------------------------
// Image -> Nodes (PPM P6 loader + Sobel edge sampling)
// -----------------------------
struct Img {
    int w=0, h=0;
    std::vector<unsigned char> rgb; // 3*w*h
};

static bool loadPPM_P6(const std::string& path, Img& out){
    std::ifstream f(path, std::ios::binary);
    if(!f) return false;

    std::string magic;
    f >> magic;
    if(magic != "P6") return false;

    // Skip comments
    auto skipComments = [&](){
        while(true){
            int c = f.peek();
            if(c == '#'){
                std::string line;
                std::getline(f, line);
                continue;
            }
            if(std::isspace(c)) { f.get(); continue; }
            break;
        }
    };

    skipComments();
    int w=0,h=0,maxv=0;
    f >> w; skipComments();
    f >> h; skipComments();
    f >> maxv;
    f.get(); // one whitespace after maxv

    if(w<=0 || h<=0 || maxv<=0) return false;

    out.w = w;
    out.h = h;
    out.rgb.resize((size_t)w*(size_t)h*3);
    f.read((char*)out.rgb.data(), (std::streamsize)out.rgb.size());
    return (bool)f;
}

static inline float luma(unsigned char r,unsigned char g,unsigned char b){
    return 0.2126f*(r/255.f) + 0.7152f*(g/255.f) + 0.0722f*(b/255.f);
}

// Build Sobel magnitude (0..1-ish)
static void sobelMag(const Img& img, std::vector<float>& mag){
    mag.assign((size_t)img.w*(size_t)img.h, 0.f);
    if(img.w < 3 || img.h < 3) return;

    auto atY = [&](int x,int y)->float{
        size_t idx = ((size_t)y*(size_t)img.w + (size_t)x)*3;
        return luma(img.rgb[idx], img.rgb[idx+1], img.rgb[idx+2]);
    };

    for(int y=1;y<img.h-1;y++){
        for(int x=1;x<img.w-1;x++){
            float tl=atY(x-1,y-1), tc=atY(x,y-1), tr=atY(x+1,y-1);
            float ml=atY(x-1,y),   mc=atY(x,y),   mr=atY(x+1,y);
            float bl=atY(x-1,y+1), bc=atY(x,y+1), br=atY(x+1,y+1);

            float gx = (-1*tl) + (1*tr)
                     + (-2*ml) + (2*mr)
                     + (-1*bl) + (1*br);
            float gy = (-1*tl) + (-2*tc) + (-1*tr)
                     + ( 1*bl) + ( 2*bc) + ( 1*br);

            float m = std::sqrt(gx*gx + gy*gy);
            mag[(size_t)y*(size_t)img.w + (size_t)x] = m;
            (void)mc;
        }
    }

    // Normalize roughly
    float mx = 1e-6f;
    for(float v: mag) mx = std::max(mx, v);
    float inv = 1.0f / mx;
    for(float& v: mag) v = clampf(v*inv, 0.f, 1.f);
}

// Sample edge points as 3D nodes (z has tiny jitter)
static void imageToNodes(const Img& img,
                         int targetN,
                         float span,
                         std::vector<glm::vec3>& outPos,
                         std::vector<glm::vec3>& outCol){
    outPos.clear();
    outCol.clear();
    if(img.w<=0 || img.h<=0) return;

    std::vector<float> mag;
    sobelMag(img, mag);

    // threshold + weighted sampling
    const float thr = 0.18f;

    // Build candidate list (keep it light)
    std::vector<int> cand;
    cand.reserve((size_t)img.w*(size_t)img.h/6);

    for(int y=1;y<img.h-1;y++){
        for(int x=1;x<img.w-1;x++){
            float m = mag[(size_t)y*(size_t)img.w + (size_t)x];
            if(m > thr) cand.push_back(y*img.w + x);
        }
    }
    if(cand.empty()) return;

    // Weighted reservoir sampling
    outPos.reserve((size_t)targetN);
    outCol.reserve((size_t)targetN);

    float aspect = (float)img.w / (float)img.h;

    for(int i=0;i<(int)cand.size();i++){
        int id = cand[i];
        int x = id % img.w;
        int y = id / img.w;
        float m = mag[(size_t)id];

        // probability increases with edge strength
        float p = 0.10f + 0.90f*(m*m);
        if(frand() > p) continue;

        float u = (float)x / (float)(img.w - 1);
        float v = (float)y / (float)(img.h - 1);

        // map to centered plane
        float px = (u - 0.5f) * span * aspect;
        float py = (0.5f - v) * span;
        float pz = frand(-0.08f, 0.08f);

        outPos.push_back(glm::vec3(px, py, pz));

        // red-only (slightly modulated by edge strength)
        float r = 0.70f + 0.30f*m;
        float g = 0.03f + 0.08f*(1.0f-m);
        float b = 0.03f + 0.08f*(1.0f-m);
        outCol.push_back(glm::vec3(r,g,b));

        if((int)outPos.size() >= targetN) break;
    }

    // If too few, relax: random pick from candidates
    while((int)outPos.size() < targetN){
        int id = cand[(int)std::floor(frand()*cand.size())];
        int x = id % img.w;
        int y = id / img.w;
        float m = mag[(size_t)id];

        float u = (float)x / (float)(img.w - 1);
        float v = (float)y / (float)(img.h - 1);

        float aspect = (float)img.w / (float)img.h;
        float px = (u - 0.5f) * span * aspect;
        float py = (0.5f - v) * span;
        float pz = frand(-0.08f, 0.08f);

        outPos.push_back(glm::vec3(px, py, pz));
        float r = 0.70f + 0.30f*m;
        float g = 0.03f + 0.08f*(1.0f-m);
        float b = 0.03f + 0.08f*(1.0f-m);
        outCol.push_back(glm::vec3(r,g,b));
    }
}

// =========================================================
// CHAOS NETWORK (nodes/edges simulation + helpers)
// =========================================================

struct Node{
    glm::vec3 pos, vel;
    glm::vec3 col;
    int life;
    int maxLife;
};

static int sampleLife(){
    const float p = 0.20f;
    float u = clampf(frand(),1e-7f,0.999999f);
    int k = (int)std::floor(std::log(1.f-u)/std::log(1.f-p));
    int life = 10 + k;
    return clampi(life,100,100000);
}

static glm::vec3 randColor(){
    // Red-only palette (random brightness/saturation)
    float r = 0.75f + 0.25f * frand();
    float g = 0.05f + 0.10f * frand();
    float b = 0.05f + 0.10f * frand();
    return glm::vec3(r, g, b);
}

static glm::vec3 flowField(const glm::vec3& p,float t){
    float x=p.x,y=p.y,z=p.z;
    float a=std::sin(1.1f*x+0.8f*y+0.7f*z+t*0.6f);
    float b=std::cos(0.7f*x-1.0f*y+0.5f*z+t*0.5f);
    float c=std::sin(0.6f*x+0.4f*y-1.2f*z+t*0.4f);
    glm::vec3 v;
    v.x=0.7f*a+0.3f*b;
    v.y=0.6f*b+0.4f*c;
    v.z=0.65f*c+0.35f*a;
    v+=glm::vec3(-p.y,p.x,0.f)*0.07f;
    return v;
}

struct CellKey{int x,y,z;bool operator==(const CellKey&o)const{return x==o.x&&y==o.y&&z==o.z;}};
struct CellKeyHash{
    size_t operator()(const CellKey&k)const noexcept{
        size_t h=1469598103934665603ULL;
        auto mix=[&](int v){h^=(uint32_t)v+0x9e3779b9+(h<<6)+(h>>2);};
        mix(k.x);mix(k.y);mix(k.z);
        return h;
    }
};

static CellKey cellOf(const glm::vec3&p,float s){
    return {(int)std::floor(p.x/s),(int)std::floor(p.y/s),(int)std::floor(p.z/s)};
}



// -----------------------------
// TRON-ish label rendering (line-stroke font, billboarded)
// - Uses engFont.h for the font system.
// -----------------------------


// =========================================================
// END CHAOS NETWORK (helpers)
// =========================================================

// ─── Multi-Cluster Group ───
struct ClusterGroup {
    std::string id;
    std::string title;
    std::string dataFile;
    glm::vec3   centerColor = glm::vec3(1.0f, 0.2f, 0.2f);
    glm::vec3   offset      = glm::vec3(0.0f);
    bool        autoOffset  = false;
    bool        liveReload  = false;
    std::string autoFetchScript;
    float       polygonRadius = 5.0f;
    ClusterLayout layout;
    float       waveT         = -1.0f;   // -1=inactive, 0+=elapsed sec
    time_t      lastMtime     = 0;
    double      lastMtimeCheck = 0.0;
    double      nextAutoUpdate = 0.0;
};
static std::vector<ClusterGroup> gClusters;

// ─── Auto-placement for N clusters (golden-angle Fibonacci spiral) ───
static glm::vec3 autoPlaceCluster(int i, int total, float spread,
                                   float minSep, const std::vector<glm::vec3>& placed) {
    const float goldenAngle = 2.39996f; // 137.5° in radians
    const int MAX_RETRY = 64;
    for (int attempt = 0; attempt < MAX_RETRY; ++attempt) {
        float angle = (float)(i + attempt) * goldenAngle;
        float r = spread * std::sqrt((float)(i + 1) / (float)(total + 1));
        r += frand(-1.5f, 1.5f);
        angle += frand(-0.15f, 0.15f);
        glm::vec3 candidate(std::cos(angle) * r, 0.0f, std::sin(angle) * r);
        bool ok = true;
        for (const auto& p : placed) {
            if (glm::distance(candidate, p) < minSep) { ok = false; break; }
        }
        if (ok) return candidate;
    }
    return glm::vec3((float)(i + 1) * minSep * 1.2f, 0.0f, 0.0f);
}

// ─── Launch a fetch script in background via NSTask ───
static bool gFetchInProgress = false;
static void triggerFetchScript(const std::string& scriptName) {
    if (gFetchInProgress) return;
    gFetchInProgress = true;
    NSString* cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    NSString* scriptNS = [NSString stringWithUTF8String:scriptName.c_str()];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        @autoreleasepool {
            NSTask* task = [[NSTask alloc] init];
            task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
            NSString* script = [cwd stringByAppendingPathComponent:scriptNS];
            task.arguments = @[script];
            task.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
            NSError* launchErr = nil;
            [task launchAndReturnError:&launchErr];
            if (launchErr) {
                NSLog(@"[Fetch] launch error: %@", launchErr);
            } else {
                [task waitUntilExit];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            gFetchInProgress = false;
        });
    });
    std::cout << "[Fetch] " << scriptName << " launched\n";
}

// ─── Launch fetch_news.py in background via NSTask ───
// Safe to call from any frame; no-ops if already running.
static void triggerNewsFetch() {
    if (gNewsRefreshing) return;
    gNewsRefreshing = true;
    NSString* cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        @autoreleasepool {
            NSTask* task = [[NSTask alloc] init];
            task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
            NSString* script = [cwd stringByAppendingPathComponent:@"fetch_news.py"];
            task.arguments = @[script];
            task.currentDirectoryURL = [NSURL fileURLWithPath:cwd];
            NSError* launchErr = nil;
            [task launchAndReturnError:&launchErr];
            if (launchErr) {
                NSLog(@"[News] launch error: %@", launchErr);
            } else {
                [task waitUntilExit];
            }
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            gNewsRefreshing = false;
            std::cout << "[News] fetch_news.py finished\n";
        });
    });
    std::cout << "[News] fetch_news.py launched\n";
}

int main(){

    gCfg = loadConfig("config.json");
    gSkipIntroWave = gCfg.skipIntroWave;

    // Determine which country's economy data to load
    // Check selected_country.txt first, fall back to "kr"
    std::string selectedCountry = "kr";
    {
        std::ifstream sc("selected_country.txt");
        if (sc.is_open()) {
            std::string line;
            if (std::getline(sc, line) && !line.empty())
                selectedCountry = line;
        }
    }
    std::string econPath = "economy.json"; // default (Korea)
    // Future: economy_us.json, economy_jp.json etc.
    // For now, single file contains country field
    EconData gEcon = loadEconData(econPath);
    gNews = loadNewsData("news.json");  // load into global for in-place reload

    // Build window title with country name
    std::string winTitle = "9Pikaso — " + gEcon.title;
    if (!gEcon.country_kr.empty()) winTitle += " [" + gEcon.country_kr + "]";

    // Apply initial camera state from config
    gYaw         = gCfg.initYaw;
    gPitch       = gCfg.initPitch;
    gPitchTarget = gCfg.initPitch;
    gPitchSide   = gCfg.initPitch;
    gDist        = gCfg.initDist;

    glfwInit();
    glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR,3);
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR,3);
    glfwWindowHint(GLFW_OPENGL_PROFILE,GLFW_OPENGL_CORE_PROFILE);
    glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT,GL_TRUE);

    GLFWwindow* window=glfwCreateWindow(1000,800,winTitle.c_str(),nullptr,nullptr);
    glfwMakeContextCurrent(window);

    glfwSetFramebufferSizeCallback(window, framebuffer_size_callback);
    glfwSetMouseButtonCallback(window, mouse_button_callback);
    glfwSetCursorPosCallback(window, cursor_pos_callback);
    glfwSetScrollCallback(window, scroll_callback);
    glfwSetKeyCallback(window, key_callback);

    gladLoadGLLoader((GLADloadproc)glfwGetProcAddress);

    // ─── WebView Overlay (Country Map Selector) ───
    CountrySelectionHandler* countryHandler = [[CountrySelectionHandler alloc] init];
    WKWebViewConfiguration* wkConfig = [[WKWebViewConfiguration alloc] init];
    [wkConfig.userContentController addScriptMessageHandler:countryHandler
                                                       name:@"countrySelected"];
    // Allow file:// access
    [wkConfig.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];

    NSWindow* nsWin = (NSWindow*)glfwGetCocoaWindow(window);
    NSView* contentView = [nsWin contentView];

    WKWebView* webView = [[WKWebView alloc] initWithFrame:contentView.bounds
                                            configuration:wkConfig];
    webView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    // Make webview background transparent so we see OpenGL briefly at transitions
    [webView setValue:@NO forKey:@"drawsBackground"];
    [contentView addSubview:webView positioned:NSWindowAbove relativeTo:nil];

    // Load country_select.html from the working directory
    NSString* cwd = [[NSFileManager defaultManager] currentDirectoryPath];
    NSString* htmlFile = [cwd stringByAppendingPathComponent:@"country_select.html"];
    NSURL* fileURL = [NSURL fileURLWithPath:htmlFile];
    NSURL* baseURL = [NSURL fileURLWithPath:cwd];
    [webView loadFileURL:fileURL allowingReadAccessToURL:baseURL];

    // Skip map selection if enabled — auto-select default country
    if (gSkipIntroWave) {
        countryHandler.countryId = @"kr";
        countryHandler.countryNameKr = @"대한민국";
        countryHandler.countrySelected = YES;
        gWebViewVisible = false;
        std::cout << "[Skip] Map selection skipped → kr\n";
    }
    gWebViewVisible = true;
    gSceneFadeIn = 0.0f;
    std::cout << "[WebView] Country map loaded" << std::endl;

    // ─── Detail Viewer WebView (right panel, viewer.html) ───
    DetailNavHandler* detailNav = [[DetailNavHandler alloc] init];
    RefreshNewsHandler* refreshHandler = [[RefreshNewsHandler alloc] init];
    WKWebViewConfiguration* detailCfg = [[WKWebViewConfiguration alloc] init];
    [detailCfg.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
    [detailCfg.userContentController addScriptMessageHandler:detailNav
                                                        name:@"navToNode"];
    [detailCfg.userContentController addScriptMessageHandler:refreshHandler
                                                        name:@"refreshNews"];
    WKWebView* detailWebView = [[WKWebView alloc] initWithFrame:NSZeroRect
                                                   configuration:detailCfg];
    detailWebView.autoresizingMask = NSViewHeightSizable | NSViewMinXMargin;
    [detailWebView setValue:@NO forKey:@"drawsBackground"];
    // Enable JavaScript confirm/alert dialogs (without UIDelegate, confirm() returns false)
    WebViewUIDelegate* detailUIDelegate = [[WebViewUIDelegate alloc] init];
    detailWebView.UIDelegate = detailUIDelegate;
    NSString* viewerPath = [cwd stringByAppendingPathComponent:@"viewer.html"];
    NSURL* viewerURL = [NSURL fileURLWithPath:viewerPath];
    // Not added to view yet — added on re-click of focused node

    // ─── Settings Panel WebView (left overlay, settings.html) ───
    SettingsUpdateHandler* settingsHandler = [[SettingsUpdateHandler alloc] init];
    WKWebViewConfiguration* settingsCfg = [[WKWebViewConfiguration alloc] init];
    [settingsCfg.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
    [settingsCfg.userContentController addScriptMessageHandler:settingsHandler
                                                          name:@"settingsUpdate"];
    WKWebView* settingsWebView = [[WKWebView alloc] initWithFrame:NSZeroRect
                                                    configuration:settingsCfg];
    settingsWebView.autoresizingMask = NSViewHeightSizable | NSViewMaxXMargin;
    [settingsWebView setValue:@NO forKey:@"drawsBackground"];
    NSString* settingsPath = [cwd stringByAppendingPathComponent:@"settings.html"];
    NSURL* settingsURL = [NSURL fileURLWithPath:settingsPath];
    // Not added to view yet — toggled via comma key

    // ─── Debug Panel WebView (right overlay, debug.html) ───
    DebugActionHandler* debugHandler = [[DebugActionHandler alloc] init];
    WKWebViewConfiguration* debugCfg = [[WKWebViewConfiguration alloc] init];
    [debugCfg.preferences setValue:@YES forKey:@"allowFileAccessFromFileURLs"];
    [debugCfg.userContentController addScriptMessageHandler:debugHandler
                                                        name:@"debugAction"];
    WKWebView* debugWebView = [[WKWebView alloc] initWithFrame:NSZeroRect
                                                  configuration:debugCfg];
    debugWebView.autoresizingMask = NSViewHeightSizable | NSViewMinXMargin;
    [debugWebView setValue:@NO forKey:@"drawsBackground"];
    NSString* debugPath = [cwd stringByAppendingPathComponent:@"debug.html"];
    NSURL* debugURL = [NSURL fileURLWithPath:debugPath];
    // Not added to view yet — toggled via backtick key

    // ─── Bitmap Font Setup ───
    BitmapFont bmpFont;
    bmpFont.init("/System/Library/Fonts/AppleSDGothicNeo.ttc", 48.0f);

    GLuint vaoBmpText = 0, vboBmpText = 0;
    glGenVertexArrays(1, &vaoBmpText);
    glGenBuffers(1, &vboBmpText);
    glBindVertexArray(vaoBmpText);
    glBindBuffer(GL_ARRAY_BUFFER, vboBmpText);
    glBufferData(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_DRAW);
    // pos(3) + uv(2) + color(4) = 9 floats, stride = 36 bytes
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 9 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 2, GL_FLOAT, GL_FALSE, 9 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(2, 4, GL_FLOAT, GL_FALSE, 9 * sizeof(float), (void*)(5 * sizeof(float)));
    glEnableVertexAttribArray(2);
    glBindVertexArray(0);

    glEnable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);
    glEnable(GL_PROGRAM_POINT_SIZE);

    // Label line buffer (billboarded "Node 1"...)
    GLuint vaoT=0, vboT=0;
    glGenVertexArrays(1, &vaoT);
    glGenBuffers(1, &vboT);
    glBindVertexArray(vaoT);
    glBindBuffer(GL_ARRAY_BUFFER, vboT);
    // dynamic, will be resized as needed
    glBufferData(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glVertexAttrib1f(2, 1.0f);  // default size=1.0 for labels
    glBindVertexArray(0);

    // Thin cyan focus-link line buffer (Turningpoint -> parent)
    GLuint vaoFL=0, vboFL=0;
    glGenVertexArrays(1, &vaoFL);
    glGenBuffers(1, &vboFL);
    glBindVertexArray(vaoFL);
    glBindBuffer(GL_ARRAY_BUFFER, vboFL);
    glBufferData(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glVertexAttrib1f(2, 1.0f);  // default size=1.0 for focus links
    glBindVertexArray(0);

    // Build shader programs
    GLuint vs = compileShader(GL_VERTEX_SHADER, kVS);
    GLuint fsLines = compileShader(GL_FRAGMENT_SHADER, kFS);
    GLuint fsPts   = compileShader(GL_FRAGMENT_SHADER, kFS_POINTS);
    GLuint progLines = linkProgram(vs, fsLines);
    GLuint progPoints = linkProgram(vs, fsPts);
    glDeleteShader(vs);
    glDeleteShader(fsLines);
    glDeleteShader(fsPts);

    // Grid floor shader program
    GLuint vsGrid = compileShader(GL_VERTEX_SHADER, kVS_GRID);
    GLuint fsGrid = compileShader(GL_FRAGMENT_SHADER, kFS_GRID);
    GLuint progGrid = linkProgram(vsGrid, fsGrid);
    glDeleteShader(vsGrid);
    glDeleteShader(fsGrid);

    // Sky glow shader program (fullscreen quad)
    GLuint vsSky = compileShader(GL_VERTEX_SHADER, kVS_SKYGLOW);
    GLuint fsSky = compileShader(GL_FRAGMENT_SHADER, kFS_SKYGLOW);
    GLuint progSkyGlow = linkProgram(vsSky, fsSky);
    glDeleteShader(vsSky);
    glDeleteShader(fsSky);

    // Lightning bolt shader program
    GLuint vsBolt = compileShader(GL_VERTEX_SHADER, kVS_BOLT);
    GLuint fsBolt = compileShader(GL_FRAGMENT_SHADER, kFS_BOLT);
    GLuint progBolt = linkProgram(vsBolt, fsBolt);
    glDeleteShader(vsBolt);
    glDeleteShader(fsBolt);

    // ── Post-processing shader programs ──
    GLuint vsPost = compileShader(GL_VERTEX_SHADER, kVS_POST);

    GLuint fsComp = compileShader(GL_FRAGMENT_SHADER, kFS_COMPOSITE);
    GLuint progComposite = linkProgram(vsPost, fsComp);
    glDeleteShader(fsComp);

    GLuint fsBright = compileShader(GL_FRAGMENT_SHADER, kFS_BRIGHTPASS);
    GLuint progBrightPass = linkProgram(vsPost, fsBright);
    glDeleteShader(fsBright);

    GLuint fsBlur = compileShader(GL_FRAGMENT_SHADER, kFS_BLUR);
    GLuint progBlur = linkProgram(vsPost, fsBlur);
    glDeleteShader(fsBlur);

    GLuint fsFxaa = compileShader(GL_FRAGMENT_SHADER, kFS_FXAA);
    GLuint progFXAA = linkProgram(vsPost, fsFxaa);
    glDeleteShader(fsFxaa);

    glDeleteShader(vsPost);  // shared VS no longer needed

    // ── HDR Framebuffers ──
    // Query actual framebuffer size (Retina may be 2x logical)
    {
        int fbW = 0, fbH = 0;
        glfwGetFramebufferSize(window, &fbW, &fbH);
        if (fbW > 0 && fbH > 0) { gW = fbW; gH = fbH; }
    }
    FBOAttachment hdrFBO = createFBO(gW, gH, GL_RGBA16F, true);
    FBOAttachment bloomFBO[2] = {
        createFBO(gW / 2, gH / 2, GL_RGBA16F, false),
        createFBO(gW / 2, gH / 2, GL_RGBA16F, false)
    };
    FBOAttachment fxaaFBO = createFBO(gW, gH, GL_RGBA8, false);

    // Track window size for FBO resize
    int prevFBOW = gW, prevFBOH = gH;

    // HDR pipeline control
    float hdrExposure      = 1.0f;    // neutral exposure
    float bloomThreshold   = 1.2f;    // only emissive nodes (>1.0 HDR) trigger bloom
    float bloomIntensity   = 0.25f;   // subtle bloom, not overwhelming
    int   bloomIterations  = 4;       // smooth blur

    // Height fog control — depth cue only, NOT screen-filling haze
    float fogFloor          = -12.0f;  // Y level of maximum fog density (grid floor)
    float heightFogDensity  = 0.15f;   // fast vertical thinning (fog only near floor)
    float heightFogStrength = 0.20f;   // very mild floor fog (was 0.55)

    // Distance fog density (set per-shader via uniform)
    const float distFogPoints = 0.012f;
    const float distFogLines  = 0.012f;
    const float distFogGrid   = 0.014f;

    // ── Print rendering parameters ──
    std::fprintf(stderr,
        "\n"
        "══════════ Rendering Parameters ══════════\n"
        "  HDR Exposure      : %.2f\n"
        "  Bloom Threshold   : %.2f\n"
        "  Bloom Intensity   : %.2f\n"
        "  Bloom Iterations  : %d\n"
        "  Fog Floor Y       : %.1f\n"
        "  Height Fog Density: %.3f\n"
        "  Height Fog Str    : %.2f\n"
        "  Dist Fog (pts)    : %.4f\n"
        "  Dist Fog (lines)  : %.4f\n"
        "  Dist Fog (grid)   : %.4f\n"
        "  FBO size          : %d × %d\n"
        "══════════════════════════════════════════\n\n",
        hdrExposure, bloomThreshold, bloomIntensity, bloomIterations,
        fogFloor, heightFogDensity, heightFogStrength,
        distFogPoints, distFogLines, distFogGrid,
        gW, gH);

    // Lightning bolt VAO/VBO (dynamic)
    GLuint vaoBolt = 0, vboBolt = 0;
    glGenVertexArrays(1, &vaoBolt);
    glGenBuffers(1, &vboBolt);
    glBindVertexArray(vaoBolt);
    glBindBuffer(GL_ARRAY_BUFFER, vboBolt);
    glBufferData(GL_ARRAY_BUFFER, 0, nullptr, GL_DYNAMIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glBindVertexArray(0);

    // Sky glow fullscreen quad VAO/VBO
    GLuint vaoSkyQuad = 0, vboSkyQuad = 0;
    {
        float quadVerts[] = {
            -1.0f, -1.0f,   1.0f, -1.0f,   1.0f,  1.0f,
            -1.0f, -1.0f,   1.0f,  1.0f,  -1.0f,  1.0f
        };
        glGenVertexArrays(1, &vaoSkyQuad);
        glGenBuffers(1, &vboSkyQuad);
        glBindVertexArray(vaoSkyQuad);
        glBindBuffer(GL_ARRAY_BUFFER, vboSkyQuad);
        glBufferData(GL_ARRAY_BUFFER, sizeof(quadVerts), quadVerts, GL_STATIC_DRAW);
        glVertexAttribPointer(0, 2, GL_FLOAT, GL_FALSE, 2 * sizeof(float), (void*)0);
        glEnableVertexAttribArray(0);
        glBindVertexArray(0);
    }

    // Grid floor VAO/VBO (large quad at Y = -0.3)
    GLuint vaoGrid = 0, vboGrid = 0;
    {
        const float S = 400.0f;
        const float Y = -12.0f;
        float gridVerts[] = {
            -S, Y, -S,   S, Y, -S,   S, Y,  S,
            -S, Y, -S,   S, Y,  S,  -S, Y,  S
        };
        glGenVertexArrays(1, &vaoGrid);
        glGenBuffers(1, &vboGrid);
        glBindVertexArray(vaoGrid);
        glBindBuffer(GL_ARRAY_BUFFER, vboGrid);
        glBufferData(GL_ARRAY_BUFFER, sizeof(gridVerts), gridVerts, GL_STATIC_DRAW);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 3 * sizeof(float), (void*)0);
        glEnableVertexAttribArray(0);
        glBindVertexArray(0);
    }

    // Background particles
    struct Particle { glm::vec3 pos, vel, col; float alpha; };
    const int PARTICLE_COUNT = 250;
    std::vector<Particle> particles(PARTICLE_COUNT);
    for (auto& p : particles) {
        float theta = frand(0.0f, 6.2832f);
        float phi   = frand(-1.0f, 1.0f);
        float r     = frand(5.0f, 55.0f);
        float cp    = std::sqrt(1.0f - phi * phi);
        p.pos = glm::vec3(std::cos(theta) * cp * r, frand(-3.0f, 8.0f), std::sin(theta) * cp * r);
        float spd = frand(0.01f, 0.04f);
        p.vel = glm::vec3(frand(-1,1), frand(-1,1), frand(-1,1));
        p.vel = glm::normalize(p.vel) * spd;
        p.alpha = frand(0.06f, 0.16f);
        p.col = glm::vec3(0.0f, 0.7f + frand(-0.1f, 0.1f), 0.85f + frand(-0.1f, 0.1f));
    }
    GLuint vaoParticle = 0, vboParticle = 0;
    {
        glGenVertexArrays(1, &vaoParticle);
        glGenBuffers(1, &vboParticle);
        glBindVertexArray(vaoParticle);
        glBindBuffer(GL_ARRAY_BUFFER, vboParticle);
        glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(PARTICLE_COUNT * 7 * sizeof(float)), nullptr, GL_DYNAMIC_DRAW);
        glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
        glEnableVertexAttribArray(0);
        glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
        glEnableVertexAttribArray(1);
        glVertexAttrib1f(2, 1.0f);  // default size=1.0 for particles
        glBindVertexArray(0);
    }

    // Build the prebuilt glyph library (A-Z, 0-9, '.')
    buildGlyphLibrary();

    // Data-driven node layout from economy.json / news.json
    const float BOUND_R = 6.0f;

    // NNode defined in cluster_layout.h
    std::vector<NNode> nodes;

    // Per-node economic metadata (parallel to nodes vector)
    struct NodeEconMeta {
        std::string id;
        std::string summary_3d;
        std::string value;
        std::string trend;
        std::string time_horizon;
        int categoryIdx = -1;
        int branchIdx   = -1;
        int  clusterIdx = -1;     // index into gClusters (-1 = unassigned)
        int score       = 1;      // 10NeAlg importance score (1-10, news branch only)
    };
    std::vector<NodeEconMeta> nodeEcon;

    // ==============================================================
    // ECONOMY CLUSTER — dynamic N-gon layout via buildCluster()
    // ==============================================================
    int numCats = (int)gEcon.categories.size();
    std::vector<int> econBranchCounts((size_t)numCats);
    std::vector<glm::vec3> econColors((size_t)numCats);
    for (int i = 0; i < numCats; ++i) {
        econBranchCounts[(size_t)i] = (int)gEcon.categories[(size_t)i].branches.size();
        econColors[(size_t)i] = gEcon.categories[(size_t)i].color;
    }

    std::vector<std::vector<int>> adj;
    std::vector<std::pair<int,int>> edges;
    float polyRadius = gCfg.polygonRadius;

    // Use config-driven center color & offset for economy (cluster 0)
    glm::vec3 econCenterColor = glm::vec3(1.0f, 0.2f, 0.2f);
    glm::vec3 econOffset      = glm::vec3(0.0f);
    float     econPolyRadius  = polyRadius;
    if (!gCfg.clusters.empty()) {
        econCenterColor = gCfg.clusters[0].centerColor;
        econOffset      = gCfg.clusters[0].offset;
        econPolyRadius  = gCfg.clusters[0].polygonRadius;
    }

    ClusterLayout econCL = buildCluster(
        numCats, econBranchCounts, econColors,
        econCenterColor, econOffset,
        econPolyRadius, gCfg.rMin, gCfg.rMax, gCfg.spreadDeg,
        nodes, adj, edges);

    // Populate economy metadata (parallel to nodes[])
    // Polygon nodes
    for (int i = 0; i < numCats; ++i) {
        NodeEconMeta meta;
        meta.categoryIdx = i;
        meta.id = gEcon.categories[(size_t)i].id;
        meta.summary_3d = gEcon.categories[(size_t)i].summary_3d;
        nodeEcon.push_back(meta);
    }
    // Center node
    nodeEcon.push_back({ gEcon.center.id, gEcon.center.summary_3d, "", "", "", -1, -1 });

    // Branch nodes
    for (int pi = 0; pi < numCats; ++pi) {
        for (int k = 0; k < econCL.branchCount[(size_t)pi]; ++k) {
            NodeEconMeta meta;
            meta.categoryIdx = pi;
            meta.branchIdx = k;
            if (k < (int)gEcon.categories[(size_t)pi].branches.size()) {
                const auto& br = gEcon.categories[(size_t)pi].branches[(size_t)k];
                meta.id = br.id;
                meta.summary_3d = br.summary_3d;
                meta.value = br.value;
                meta.trend = br.trend;
                meta.time_horizon = br.time_horizon;
            }
            nodeEcon.push_back(meta);
        }
    }

    // Populate node labels from economy data
    gCfg.nodeNames.clear();
    gCfg.nodeNames[econCL.centerIdx] = gEcon.center.name;
    for (int pi = 0; pi < numCats; ++pi) {
        gCfg.nodeNames[econCL.firstIdx + pi] = gEcon.categories[(size_t)pi].name;
        for (int k = 0; k < econCL.branchCount[(size_t)pi]; ++k) {
            int idx = econCL.branchStart[(size_t)pi] + k;
            if (k < (int)gEcon.categories[(size_t)pi].branches.size())
                gCfg.nodeNames[idx] = gEcon.categories[(size_t)pi].branches[(size_t)k].name;
        }
    }
    gCfg.groupTitle = gEcon.title;

    // Populate gClusters[0] for economy
    {
        ClusterGroup cg;
        cg.id = (!gCfg.clusters.empty()) ? gCfg.clusters[0].id : "economy";
        cg.title = gEcon.title;
        cg.dataFile = econPath;
        cg.centerColor = econCenterColor;
        cg.offset = econOffset;
        cg.layout = econCL;
        cg.polygonRadius = econPolyRadius;
        gClusters.push_back(cg);
    }

    // ==============================================================
    // NEWS CLUSTER — independent node group beside the economy map
    // ==============================================================
    // Config-driven offset and color for news (cluster 1)
    glm::vec3 newsCenterColor = glm::vec3(0.65f, 0.20f, 0.85f);
    float     newsPolyRadius  = polyRadius;
    bool      newsAutoOffset  = true;
    glm::vec3 newsOffsetCfg   = glm::vec3(15.0f, 0.0f, 0.0f);
    if (gCfg.clusters.size() > 1) {
        newsCenterColor = gCfg.clusters[1].centerColor;
        newsPolyRadius  = gCfg.clusters[1].polygonRadius;
        newsAutoOffset  = gCfg.clusters[1].autoOffset;
        if (!newsAutoOffset)
            newsOffsetCfg = gCfg.clusters[1].offset;
    }

    // Auto-place: golden-angle spiral placement
    glm::vec3 NEWS_OFFSET = newsOffsetCfg;
    if (newsAutoOffset) {
        std::vector<glm::vec3> placed = { econOffset };
        float minSep = std::max(econPolyRadius, newsPolyRadius) * 2.5f;
        NEWS_OFFSET = autoPlaceCluster(1, 2, 18.0f, minSep, placed);
    }

    ClusterLayout newsCL; // empty if no news data

    if (!gNews.categories.empty()) {
        int newsNumCats = (int)gNews.categories.size();
        std::vector<int> newsBranchCounts((size_t)newsNumCats);
        std::vector<glm::vec3> newsColors((size_t)newsNumCats);
        for (int i = 0; i < newsNumCats; ++i) {
            newsBranchCounts[(size_t)i] = (int)gNews.categories[(size_t)i].branches.size();
            newsColors[(size_t)i] = gNews.categories[(size_t)i].color;
        }

        newsCL = buildCluster(
            newsNumCats, newsBranchCounts, newsColors,
            newsCenterColor, NEWS_OFFSET,
            newsPolyRadius, gCfg.rMin, gCfg.rMax, gCfg.spreadDeg,
            nodes, adj, edges);

        // Populate news metadata
        // Polygon nodes
        for (int i = 0; i < newsNumCats; ++i) {
            NodeEconMeta meta;
            meta.clusterIdx = 1;
            meta.categoryIdx = i;
            meta.id = gNews.categories[(size_t)i].id;
            meta.summary_3d = gNews.categories[(size_t)i].summary_3d;
            nodeEcon.push_back(meta);
            gCfg.nodeNames[newsCL.firstIdx + i] = gNews.categories[(size_t)i].name;
        }
        // Center
        nodeEcon.push_back({gNews.center.id, gNews.center.summary_3d, "", "", "", -1, -1, 1});
        gCfg.nodeNames[newsCL.centerIdx] = gNews.center.name;

        // Branch nodes (with score-based color brightness)
        for (int pi = 0; pi < newsNumCats; ++pi) {
            for (int k = 0; k < newsCL.branchCount[(size_t)pi]; ++k) {
                int idx = newsCL.branchStart[(size_t)pi] + k;

                // Score-based brightness
                int brScore = 1;
                if (k < (int)gNews.categories[(size_t)pi].branches.size())
                    brScore = gNews.categories[(size_t)pi].branches[(size_t)k].score;
                float scoreBright = 0.55f + (float)(brScore - 1) / 9.0f * 0.60f;
                glm::vec3 baseCol = gNews.categories[(size_t)pi].color;
                nodes[(size_t)idx].col = glm::clamp(baseCol * scoreBright, 0.0f, 1.0f);

                NodeEconMeta meta;
                meta.clusterIdx = 1;
                meta.categoryIdx = pi;
                meta.branchIdx = k;
                if (k < (int)gNews.categories[(size_t)pi].branches.size()) {
                    const auto& br = gNews.categories[(size_t)pi].branches[(size_t)k];
                    meta.id = br.id;
                    meta.summary_3d = br.summary_3d;
                    meta.value = br.value;
                    meta.trend = br.trend;
                    meta.score = br.score;
                    gCfg.nodeNames[idx] = br.source.empty() ? br.name : br.source;
                }
                nodeEcon.push_back(meta);
            }
        }

        int newsTotalBranches = 0;
        for (int pi = 0; pi < newsNumCats; ++pi)
            newsTotalBranches += newsCL.branchCount[(size_t)pi];

        std::cout << "[News] Cluster created: " << newsNumCats << " cats, "
                  << newsTotalBranches << " articles, offset ("
                  << NEWS_OFFSET.x << "," << NEWS_OFFSET.y << "," << NEWS_OFFSET.z << ")" << std::endl;

        // Adjust camera to see both clusters
        gDefaultTarget = NEWS_OFFSET * 0.5f;
        gFocusTarget = gDefaultTarget;
        gDist = std::max(gDist, 22.0f);

        // Populate gClusters[1] for news
        ClusterGroup ncg;
        ncg.id = (gCfg.clusters.size() > 1) ? gCfg.clusters[1].id : "news";
        ncg.title = gNews.title;
        ncg.dataFile = "news.json";
        ncg.centerColor = newsCenterColor;
        ncg.offset = NEWS_OFFSET;
        ncg.liveReload = (gCfg.clusters.size() > 1) ? gCfg.clusters[1].liveReload : true;
        ncg.autoFetchScript = (gCfg.clusters.size() > 1) ? gCfg.clusters[1].autoFetchScript : "fetch_news.py";
        ncg.layout = newsCL;
        ncg.polygonRadius = newsPolyRadius;
        gClusters.push_back(ncg);
    }

    // ─── Build additional clusters (index 2+) from config ───
    if (gCfg.clusters.size() > 2) {
        for (size_t ci = 2; ci < gCfg.clusters.size(); ++ci) {
            const auto& cc = gCfg.clusters[ci];

            std::cerr << "[Init] Building cluster ci=" << ci << " id=" << cc.id
                      << " dataFile=" << cc.dataFile << "\n";
            NewsData freshData = loadNewsData(cc.dataFile);
            if (freshData.categories.empty()) {
                std::cerr << "[Init] Cluster " << cc.id << ": no data in "
                          << cc.dataFile << ", skip\n";
                continue;
            }
            std::cerr << "[Init] Data loaded: " << freshData.categories.size() << " cats\n";

            // Auto-place: collect existing offsets
            std::vector<glm::vec3> placed;
            for (const auto& cg : gClusters) placed.push_back(cg.offset);
            float minSep = cc.polygonRadius * 2.5f;
            glm::vec3 offset = cc.autoOffset
                ? autoPlaceCluster((int)ci, (int)gCfg.clusters.size(), 18.0f, minSep, placed)
                : cc.offset;

            // Build cluster layout
            int numCats = (int)freshData.categories.size();
            std::vector<int> brCounts((size_t)numCats);
            std::vector<glm::vec3> brColors((size_t)numCats);
            for (int k = 0; k < numCats; ++k) {
                brCounts[(size_t)k] = (int)freshData.categories[(size_t)k].branches.size();
                brColors[(size_t)k] = freshData.categories[(size_t)k].color;
            }
            ClusterLayout cl = buildCluster(
                numCats, brCounts, brColors,
                cc.centerColor, offset,
                cc.polygonRadius, gCfg.rMin, gCfg.rMax, gCfg.spreadDeg,
                nodes, adj, edges);

            // Metadata — polygon nodes
            for (int k = 0; k < numCats; ++k) {
                NodeEconMeta meta;
                meta.clusterIdx = (int)ci;
                meta.categoryIdx = k;
                meta.id = freshData.categories[(size_t)k].id;
                meta.summary_3d = freshData.categories[(size_t)k].summary_3d;
                nodeEcon.push_back(meta);
                gCfg.nodeNames[cl.firstIdx + k] = freshData.categories[(size_t)k].name;
            }
            // Center
            {
                NodeEconMeta cmeta;
                cmeta.id = freshData.center.id;
                cmeta.summary_3d = freshData.center.summary_3d;
                cmeta.clusterIdx = (int)ci;
                nodeEcon.push_back(cmeta);
                gCfg.nodeNames[cl.centerIdx] = freshData.center.name;
            }
            // Branch nodes
            for (int pi = 0; pi < numCats; ++pi) {
                for (int k = 0; k < cl.branchCount[(size_t)pi]; ++k) {
                    int idx = cl.branchStart[(size_t)pi] + k;
                    int brScore = 1;
                    if (k < (int)freshData.categories[(size_t)pi].branches.size())
                        brScore = freshData.categories[(size_t)pi].branches[(size_t)k].score;
                    float scoreBright = 0.55f + (float)(brScore - 1) / 9.0f * 0.60f;
                    nodes[(size_t)idx].col = glm::clamp(
                        freshData.categories[(size_t)pi].color * scoreBright, 0.0f, 1.0f);
                    NodeEconMeta meta;
                    meta.clusterIdx = (int)ci;
                    meta.categoryIdx = pi;
                    meta.branchIdx = k;
                    if (k < (int)freshData.categories[(size_t)pi].branches.size()) {
                        const auto& br = freshData.categories[(size_t)pi].branches[(size_t)k];
                        meta.id = br.id; meta.summary_3d = br.summary_3d;
                        meta.value = br.value; meta.trend = br.trend; meta.score = br.score;
                        gCfg.nodeNames[idx] = br.source.empty() ? br.name : br.source;
                    }
                    nodeEcon.push_back(meta);
                }
            }

            // Register ClusterGroup
            ClusterGroup cg;
            cg.id = cc.id;
            cg.title = cc.title.empty() ? freshData.title : cc.title;
            cg.dataFile = cc.dataFile;
            cg.centerColor = cc.centerColor;
            cg.offset = offset;
            cg.liveReload = cc.liveReload;
            cg.autoFetchScript = cc.autoFetchScript;
            cg.polygonRadius = cc.polygonRadius;
            cg.layout = cl;
            cg.waveT = gSkipIntroWave ? -1.0f : 0.0f; // skip or play wave animation
            gClusters.push_back(cg);

            std::cerr << "[Init] Cluster '" << cc.id << "' built — "
                      << numCats << " cats, "
                      << cl.totalNodes << " nodes, offset ("
                      << offset.x << "," << offset.y << "," << offset.z << ")\n";
        }
    }

    // Populate cluster ID lookup for writeFocusedIPC
    gClusterIds.clear();
    for (const auto& cg : gClusters) gClusterIds.push_back(cg.id);

    // ─── Per-node glow timer (for refresh change detection) ───
    std::vector<float> nodeGlowTimer(nodes.size(), 0.0f);  // >0 = seconds of glow remaining

    // ─── News auto-update locals ───
    // Per-cluster waveT is now in gClusters[ci].waveT
    // These legacy locals delegate to gClusters for backward compat
    auto getActiveWave = [&](float& outT, glm::vec3& outOrig) {
        outT = -1.0f;
        outOrig = glm::vec3(0.0f);
        for (const auto& cg : gClusters) {
            if (cg.waveT >= 0.0f) { outT = cg.waveT; outOrig = cg.offset; }
        }
    };
    double      lastStatusWrite  = 0.0;
    // Initialize per-cluster mtime + auto-update timers
    for (auto& cg : gClusters) {
        if (cg.liveReload) cg.nextAutoUpdate = glfwGetTime() + kNewsInterval;
        if (cg.liveReload) {
            struct stat st;
            if (stat(cg.dataFile.c_str(), &st) == 0) cg.lastMtime = st.st_mtime;
        }
    }

    // Reload any live-reload cluster in-place (colors + metadata), then trigger wave.
    // Only updates min(oldCount, newCount) branches per category (no node add/remove).
    // Detects changed items and applies glow effect to updated nodes.
    auto reloadClusterInPlace = [&](int ci) {
        if (ci < 0 || ci >= (int)gClusters.size()) return;
        auto& cg = gClusters[(size_t)ci];
        const auto& CL = cg.layout;
        if (CL.centerIdx < 0) return;

        // ── Snapshot old branch IDs before reload ──
        int nCats = CL.numCategories;
        std::vector<std::vector<std::string>> oldBranchIds((size_t)nCats);
        for (int pi = 0; pi < nCats; ++pi) {
            int brCnt = CL.branchCount[(size_t)pi];
            oldBranchIds[(size_t)pi].resize((size_t)brCnt);
            for (int k = 0; k < brCnt; ++k) {
                int idx = CL.branchStart[(size_t)pi] + k;
                if (idx < (int)nodeEcon.size())
                    oldBranchIds[(size_t)pi][(size_t)k] = nodeEcon[(size_t)idx].id;
            }
        }

        NewsData freshData = loadNewsData(cg.dataFile);
        if (freshData.categories.empty()) {
            std::cerr << "[" << cg.id << "] reload: empty categories, skip\n";
            return;
        }
        // Keep gNews global in sync for backward compat (news cluster)
        if (ci == 1) gNews = freshData;

        int freshNumCats = std::min((int)freshData.categories.size(), nCats);

        // Update polygon node colors
        for (int i = 0; i < nCats; i++) {
            int ni = CL.firstIdx + i;
            if (ni >= (int)nodes.size()) break;
            glm::vec3 col = (i < freshNumCats) ? freshData.categories[(size_t)i].color : cg.centerColor;
            nodes[(size_t)ni].col = col;
            if (i < freshNumCats)
                gCfg.nodeNames[ni] = freshData.categories[(size_t)i].name;
        }

        // Update center node
        if (CL.centerIdx >= 0 && CL.centerIdx < (int)nodes.size()) {
            nodes[(size_t)CL.centerIdx].col = cg.centerColor;
            if (!freshData.center.name.empty())
                gCfg.nodeNames[CL.centerIdx] = freshData.center.name;
        }

        // ── Update branch nodes & detect changes ──
        int updatedCount = 0;
        for (int pi = 0; pi < nCats; ++pi) {
            int brCnt = CL.branchCount[(size_t)pi];
            for (int k = 0; k < brCnt; ++k) {
                int idx = CL.branchStart[(size_t)pi] + k;
                if (idx >= (int)nodes.size()) break;

                int newCnt = (pi < freshNumCats) ? (int)freshData.categories[(size_t)pi].branches.size() : 0;
                int brScore = (pi < freshNumCats && k < newCnt)
                              ? freshData.categories[(size_t)pi].branches[(size_t)k].score : 1;
                float scoreBright = 0.55f + (float)(brScore - 1) / 9.0f * 0.60f;
                glm::vec3 baseCol = (pi < freshNumCats) ? freshData.categories[(size_t)pi].color : cg.centerColor;
                nodes[(size_t)idx].col = glm::clamp(baseCol * scoreBright, 0.0f, 1.0f);

                // Detect if this branch's content changed
                std::string newId;
                if ((size_t)idx < nodeEcon.size()) {
                    if (pi < freshNumCats && k < newCnt)
                        newId = freshData.categories[(size_t)pi].branches[(size_t)k].id;

                    bool changed = false;
                    if (k < (int)oldBranchIds[(size_t)pi].size())
                        changed = (!newId.empty() && newId != oldBranchIds[(size_t)pi][(size_t)k]);
                    else
                        changed = !newId.empty();

                    if (changed) {
                        if (idx < (int)nodeGlowTimer.size())
                            nodeGlowTimer[(size_t)idx] = 3.5f;
                        updatedCount++;
                    }

                    nodeEcon[(size_t)idx].score = brScore;
                    if (pi < freshNumCats && k < newCnt) {
                        const auto& br = freshData.categories[(size_t)pi].branches[(size_t)k];
                        nodeEcon[(size_t)idx].id         = br.id;
                        nodeEcon[(size_t)idx].summary_3d = br.summary_3d;
                        nodeEcon[(size_t)idx].value      = br.value;
                        nodeEcon[(size_t)idx].trend      = br.trend;
                        gCfg.nodeNames[idx]              = br.source.empty() ? br.name : br.source;
                    }
                }
            }
        }

        // Kick off photon-collision wave animation
        cg.waveT = 0.0f;

        // Reset auto-timer for this cluster
        cg.nextAutoUpdate = glfwGetTime() + kNewsInterval;

        if (updatedCount > 0)
            std::cout << "[" << cg.id << "] Reloaded — " << updatedCount << " item(s) updated (glow applied)\n";
        else
            std::cout << "[" << cg.id << "] Reloaded — no changes detected\n";
    };

    // Write news_status.json for viewer.html timer (at most once per second)
    auto writeNewsStatus = [&](double nowT) {
        if (nowT - lastStatusWrite < 1.0) return;
        lastStatusWrite = nowT;
        std::ofstream f("news_status.json");
        if (!f.is_open()) return;
        double remaining = (gClusters.size() > 1) ? (gClusters[1].nextAutoUpdate - nowT) : 0.0;
        if (remaining < 0.0) remaining = 0.0;
        f << "{"
          << "\"refreshing\":"   << (gNewsRefreshing ? "true" : "false") << ","
          << "\"nextUpdateSec\":" << (int)remaining << ","
          << "\"intervalSec\":"   << (int)kNewsInterval << ","
          << "\"lastUpdated\":\""  << gNews.lastUpdated << "\""
          << "}";
    };

    // Trigger one fetch at startup (runs in background, won't block)
    if (!gNews.categories.empty()) {
        triggerNewsFetch();
        std::cout << "[News] Initial fetch triggered at startup\n";
    }

    // Build static vertex buffers
    std::vector<float> pointVerts;
    pointVerts.reserve((size_t)nodes.size() * 7);

    for (int i = 0; i < (int)nodes.size(); i++) {
        // Compute score-based size multiplier for news branch nodes
        float sizeMul = 1.0f;
        if (i < (int)nodeEcon.size() && nodeEcon[i].clusterIdx >= 0 && nodeEcon[i].branchIdx >= 0) {
            int ci = nodeEcon[i].clusterIdx;
            if (ci < (int)gClusters.size() && gClusters[(size_t)ci].liveReload) {
                int sc = nodeEcon[i].score; // 1-10
                sizeMul = 0.6f + (float)(sc - 1) / 9.0f * 1.0f; // 0.6x ~ 1.6x
            }
        }
        pointVerts.insert(pointVerts.end(), {
            nodes[i].pos.x, nodes[i].pos.y, nodes[i].pos.z,
            nodes[i].col.r, nodes[i].col.g, nodes[i].col.b, 1.0f,
            sizeMul
        });
    }

    std::vector<float> lineVerts;
    // edges.size() is the actual number of edges, each edge has 2 vertices, each vertex has 7 floats
    size_t E = edges.size();
    lineVerts.reserve(E * 2 * 7);
    for (int i = 0; i < (int)nodes.size(); i++) {
        for (int j : adj[i]) {
            if (j <= i) continue;
            // edges.push_back({i, j}); // already filled above, do not push again

            glm::vec3 mid = 0.5f * (nodes[i].col + nodes[j].col);
            float alpha = 0.55f;
            lineVerts.insert(lineVerts.end(), {
                nodes[i].pos.x, nodes[i].pos.y, nodes[i].pos.z,
                mid.r, mid.g, mid.b, alpha
            });
            lineVerts.insert(lineVerts.end(), {
                nodes[j].pos.x, nodes[j].pos.y, nodes[j].pos.z,
                mid.r, mid.g, mid.b, alpha
            });
        }
    }

    // Upload once
    GLuint vaoP, vboP, vaoL, vboL;
    glGenVertexArrays(1, &vaoP);
    glGenBuffers(1, &vboP);
    glBindVertexArray(vaoP);
    glBindBuffer(GL_ARRAY_BUFFER, vboP);
    glBufferData(GL_ARRAY_BUFFER, pointVerts.size() * sizeof(float), pointVerts.data(), GL_DYNAMIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 8 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 8 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glVertexAttribPointer(2, 1, GL_FLOAT, GL_FALSE, 8 * sizeof(float), (void*)(7 * sizeof(float)));
    glEnableVertexAttribArray(2);

    glGenVertexArrays(1, &vaoL);
    glGenBuffers(1, &vboL);
    glBindVertexArray(vaoL);
    glBindBuffer(GL_ARRAY_BUFFER, vboL);
    glBufferData(GL_ARRAY_BUFFER, lineVerts.size() * sizeof(float), lineVerts.data(), GL_DYNAMIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);
    glVertexAttrib1f(2, 1.0f);  // default size=1.0 for lines (no score scaling)

    glBindVertexArray(0);

    double last = glfwGetTime();

    // ─── Electrical storm state ───
    struct LightningBolt {
        std::vector<glm::vec3> points; // zigzag vertices
        glm::vec4 color;
        double birthTime;
        float lifetime; // seconds
    };
    std::vector<LightningBolt> activeBolts;
    double nextBoltTime   = glfwGetTime() + 2.0 + (double)(rand() % 5000) / 1000.0;
    float  lightningFlash = 0.0f;       // current flash brightness (0..1)
    double flashDecayStart = 0.0;
    auto spawnBolt = [&](double now) {
        LightningBolt bolt;
        // Random direction around camera focus, 40-80 units away
        float angle = ((float)(rand() % 3600)) / 10.0f * 3.14159f / 180.0f;
        float dist  = 40.0f + (float)(rand() % 400) / 10.0f;
        float cx = gFocusTarget.x + cosf(angle) * dist;
        float cz = gFocusTarget.z + sinf(angle) * dist;
        float topY  = 25.0f + (float)(rand() % 150) / 10.0f;
        float botY  = -12.0f; // grid floor level
        int segs = 3 + rand() % 3; // 3-5 segments
        bolt.points.push_back(glm::vec3(cx, topY, cz));
        for (int i = 1; i < segs; i++) {
            float t = (float)i / (float)segs;
            float jx = ((float)(rand() % 100) / 100.0f - 0.5f) * 8.0f;
            float jz = ((float)(rand() % 100) / 100.0f - 0.5f) * 8.0f;
            bolt.points.push_back(glm::vec3(cx + jx, topY * (1.0f - t) + botY * t, cz + jz));
        }
        bolt.points.push_back(glm::vec3(cx + ((float)(rand()%100)/100.f-0.5f)*3.0f, botY, cz + ((float)(rand()%100)/100.f-0.5f)*3.0f));
        bolt.color = glm::vec4(0.7f, 0.95f, 1.0f, 0.9f);
        bolt.birthTime = now;
        bolt.lifetime = 0.06f + (float)(rand() % 80) / 1000.0f; // 0.06-0.14s
        activeBolts.push_back(bolt);
        // Trigger flash
        lightningFlash = 0.05f + (float)(rand() % 80) / 1000.0f; // 0.05-0.13
        flashDecayStart = now;
    };

    // Config hot-reload watcher
    ConfigWatcher gCfgWatcher;
    gCfgWatcher.init("config.json");

    // Precompute bounds for drift
    const float boundR = BOUND_R;
    const float maxSpeed = 0.22f;

    // Reusable CPU buffers for per-frame VBO updates
    std::vector<float> pointDyn(pointVerts.size());
    std::vector<float> lineDyn(lineVerts.size());

    // =========================================================
    // END BASELINE RANDOM RED NETWORK
    // =========================================================

    int frameCount = 0;
    while(!glfwWindowShouldClose(window)){
        ++frameCount;

        // --------------------------------------------------
        // WebView → OpenGL transition check
        // --------------------------------------------------
        if (gWebViewVisible && countryHandler.countrySelected) {
            gWebViewVisible = false;
            gSceneFadeIn = 0.0f;
            std::string selId = [countryHandler.countryId UTF8String] ?: "kr";
            std::string selName = [countryHandler.countryNameKr UTF8String] ?: "";
            std::cout << "[WebView] Country selected: " << selId << " (" << selName << ")" << std::endl;

            // Remove webview on main thread (already on main thread in GLFW loop)
            dispatch_async(dispatch_get_main_queue(), ^{
                [webView removeFromSuperview];
            });

            // Update window title with selected country
            std::string newTitle = "9Pikaso — ECONOMY MAP [" + selName + "]";
            glfwSetWindowTitle(window, newTitle.c_str());
        }

        // Handle ESC / third-click → close detail panel
        if (gDetailClose) {
            gDetailClose = false;
            if (gDetailVisible) {
                gDetailVisible = false;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [detailWebView removeFromSuperview];
                });
                std::cout << "[Detail] closed" << std::endl;
            }
        }

        // ─── Settings Panel toggle (comma key) ───
        {
            static bool prevSettingsVisible = false;
            if (gSettingsVisible != prevSettingsVisible) {
                prevSettingsVisible = gSettingsVisible;
                if (gSettingsVisible) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        NSRect bounds = contentView.bounds;
                        CGFloat panelW = std::min((CGFloat)320.0, bounds.size.width * 0.3);
                        settingsWebView.frame = NSMakeRect(0, 0, panelW, bounds.size.height);
                        [contentView addSubview:settingsWebView positioned:NSWindowAbove relativeTo:nil];
                        [settingsWebView loadFileURL:settingsURL allowingReadAccessToURL:baseURL];
                    });
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [settingsWebView removeFromSuperview];
                    });
                }
            }
        }

        // ─── Debug Panel toggle (backtick key) ───
        {
            static bool prevDebugVisible = false;
            if (gDebugVisible != prevDebugVisible) {
                prevDebugVisible = gDebugVisible;
                if (gDebugVisible) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        NSRect bounds = contentView.bounds;
                        CGFloat panelW = std::min((CGFloat)270.0, bounds.size.width * 0.25);
                        CGFloat x = bounds.size.width - panelW;
                        debugWebView.frame = NSMakeRect(x, 0, panelW, bounds.size.height);
                        [contentView addSubview:debugWebView positioned:NSWindowAbove relativeTo:nil];
                        [debugWebView loadFileURL:debugURL allowingReadAccessToURL:baseURL];
                    });
                } else {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        [debugWebView removeFromSuperview];
                    });
                }
            }
        }

        // ─── Settings update handler → write to config.json ───
        if (settingsHandler.updatePending) {
            settingsHandler.updatePending = NO;
            std::string jsonStr = [settingsHandler.settingsJSON UTF8String] ?: "";
            if (!jsonStr.empty()) {
                try {
                    auto msg = nlohmann::json::parse(jsonStr);
                    std::string key = msg.value("key", "");
                    auto val = msg["value"];

                    // Read existing config
                    nlohmann::json cj;
                    std::ifstream cfin("config.json");
                    if (cfin.is_open()) { cfin >> cj; cfin.close(); }

                    // Handle reset
                    if (key == "_reset") {
                        std::cout << "[Settings] Reset to defaults requested\n";
                        // Just reload — user should manually reset config.json
                    } else if (!key.empty()) {
                        // Parse "section.field" or "section[idx].field"
                        auto dot = key.find('.');
                        if (dot != std::string::npos) {
                            std::string sec = key.substr(0, dot);
                            std::string fld = key.substr(dot + 1);

                            // Check for bracket notation: "clusters[0].polygonRadius"
                            auto bracket = sec.find('[');
                            if (bracket != std::string::npos) {
                                auto bracketEnd = sec.find(']', bracket);
                                if (bracketEnd != std::string::npos) {
                                    std::string arrName = sec.substr(0, bracket);
                                    int arrIdx = std::stoi(sec.substr(bracket + 1, bracketEnd - bracket - 1));
                                    if (cj.contains(arrName) && cj[arrName].is_array()
                                        && arrIdx >= 0 && arrIdx < (int)cj[arrName].size()) {
                                        cj[arrName][arrIdx][fld] = val;
                                    }
                                }
                            } else {
                                cj[sec][fld] = val;
                            }

                            std::ofstream cfout("config.json");
                            if (cfout.is_open()) {
                                cfout << cj.dump(2);
                                cfout.close();
                            }
                            std::cout << "[Settings] " << key << " = " << val << std::endl;
                        }
                    }
                } catch (const std::exception& e) {
                    std::cerr << "[Settings] Parse error: " << e.what() << std::endl;
                }
            }
        }

        // Handle HTML viewer click → navigate 3D to that node
        if (detailNav.navPending) {
            detailNav.navPending = NO;
            std::string targetId = [detailNav.navId UTF8String] ?: "";
            if (!targetId.empty()) {
                // Find matching node index by id
                int found = -1;
                for (int i = 0; i < (int)nodeEcon.size(); i++) {
                    if (nodeEcon[i].id == targetId) { found = i; break; }
                }
                if (found >= 0 && found < (int)nodes.size()) {
                    gFocusIdx = found;
                    gFlyActive = true;
                    gFlyT = 0.0f;
                    gFlyStartTarget = gFocusTarget;
                    gFlyGoalTarget = nodes[found].pos;
                    gFlyStartDist = gDist;
                    gFlyGoalDist = 1.2f;
                    // Update IPC
                    {
                        const auto& m = nodeEcon[(size_t)found];
                        writeFocusedIPC(m.id, m.categoryIdx, m.branchIdx, m.clusterIdx);
                    }
                    std::cout << "[Detail] nav → " << targetId << " (idx " << found << ")" << std::endl;
                }
            }
        }

        // Handle 'M' key → return to map
        if (gReturnToMap && !gWebViewVisible) {
            gReturnToMap = false;
            gWebViewVisible = true;
            gSceneFadeIn = 0.0f;
            countryHandler.countrySelected = NO;
            if (gDetailVisible) {
                gDetailVisible = false;
                dispatch_async(dispatch_get_main_queue(), ^{
                    [detailWebView removeFromSuperview];
                });
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                [contentView addSubview:webView positioned:NSWindowAbove relativeTo:nil];
                [webView loadFileURL:fileURL allowingReadAccessToURL:baseURL];
            });
            clearFocus();
            std::cout << "[WebView] Returned to country map (M key)" << std::endl;
        }

        // Scene fade-in after webview removal (0 → 1 over ~1.5 seconds)
        if (!gWebViewVisible && gSceneFadeIn < 1.0f) {
            gSceneFadeIn += (float)(glfwGetTime() - last > 0 ? glfwGetTime() - last : 0.016) / 1.5f;
            if (gSceneFadeIn > 1.0f) gSceneFadeIn = 1.0f;
        }

        // --------------------------------------------------
        // Click picking (screen-space distance test)
        // Runs on mouse RELEASE (click vs drag is handled in the callback)
        // --------------------------------------------------
        // Skip click picking while webview is visible
        if (gClickPending && gWebViewVisible) {
            gClickPending = false;
        }
        if (gClickPending) {
            gClickPending = false;

            // Query current sizes (resize + Retina safe)
            int fbW = 0, fbH = 0;
            int winW = 0, winH = 0;
            glfwGetFramebufferSize(window, &fbW, &fbH);
            glfwGetWindowSize(window, &winW, &winH);
            fbW = std::max(1, fbW); fbH = std::max(1, fbH);
            winW = std::max(1, winW); winH = std::max(1, winH);

            // Cursor positions are in window coordinates (logical points)
            double mx = gClickX;
            double my = gClickY;

            // Use framebuffer aspect for projection (matches rendering)
            float aspect = (float)fbW / (float)fbH;
            glm::mat4 projPick = glm::perspective(glm::radians(60.0f), aspect, 0.01f, 500.0f);

            glm::vec3 targetPick = (gFocusIdx >= 0 ? gFocusTarget : gDefaultTarget);

            glm::vec3 offsetPick;
            glm::vec3 upPick;
            if (gViewMode == 2) {
                offsetPick.x = std::cos(gYaw) * gDist;
                offsetPick.y = std::sin(gYaw) * gDist;
                offsetPick.z = 0.0f;
                upPick = glm::vec3(0.0f, 0.0f, 1.0f);
            } else {
                offsetPick.x = std::cos(gYaw) * std::cos(gPitch) * gDist;
                offsetPick.y = std::sin(gPitch) * gDist;
                offsetPick.z = std::sin(gYaw) * std::cos(gPitch) * gDist;
                if (std::abs(gPitch) > 1.4f) {
                    float sign = (gPitch > 0.0f) ? -1.0f : 1.0f;
                    upPick = glm::vec3(std::cos(gYaw) * sign, 0.0f, std::sin(gYaw) * sign);
                } else {
                    upPick = glm::vec3(0, 1, 0);
                }
            }
            glm::vec3 camPick = targetPick + offsetPick;
            glm::mat4 viewPick = glm::lookAt(camPick, targetPick, upPick);
            glm::mat4 mvpPick = projPick * viewPick;

            int best = -1;
            float bestScore = 1e9f;

            for (int i = 0; i < (int)nodes.size(); i++) {
                glm::vec4 clip = mvpPick * glm::vec4(nodes[i].pos, 1.0f);
                if (clip.w <= 0.0f) continue;

                glm::vec3 ndc = glm::vec3(clip) / clip.w;
                // Map to the SAME coordinate system as the cursor (window coords)
                float sx = (ndc.x * 0.5f + 0.5f) * (float)winW;
                float sy = (0.5f - ndc.y * 0.5f) * (float)winH;

                float dx = (float)mx - sx;
                float dy = (float)my - sy;
                float d = std::sqrt(dx * dx + dy * dy);

                // Match vertex shader point sizing:
                // gl_PointSize = clamp(40.0 / w, 2.0, 80.0);
                float w = std::max(clip.w, 0.001f);
                float pt = clampf(40.0f / w, 2.0f, 80.0f);

                // Click radius scales with point size so nodes remain clickable after zoom-out resets.
                float radius = clampf(pt * 0.85f + 6.0f, 10.0f, 72.0f);

                if (d <= radius) {
                    if (d < bestScore) {
                        bestScore = d;
                        best = i;
                    }
                }
            }

            if (best >= 0) {
                bool alreadyFocused = (best == gFocusIdx);

                // Always update focus + write IPC
                gFocusIdx = best;
                if (best < (int)nodeEcon.size()) {
                    const auto& m = nodeEcon[(size_t)best];
                    writeFocusedIPC(m.id, m.categoryIdx, m.branchIdx, m.clusterIdx);
                }

                if (alreadyFocused) {
                    // Re-click on same node → toggle detail panel
                    if (!gDetailVisible) {
                        gDetailVisible = true;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            NSRect bounds = contentView.bounds;
                            CGFloat frac = 0.45;
                            detailWebView.frame = NSMakeRect(
                                bounds.size.width * (1.0 - frac), 0,
                                bounds.size.width * frac, bounds.size.height);
                            [contentView addSubview:detailWebView positioned:NSWindowAbove relativeTo:nil];
                            [detailWebView loadFileURL:viewerURL allowingReadAccessToURL:baseURL];
                        });
                        std::cout << "[Detail] opened" << std::endl;
                    } else {
                        gDetailClose = true; // close on third click
                    }
                } else {
                    // New node → close detail if open, fly to node
                    if (gDetailVisible) {
                        gDetailVisible = false;
                        dispatch_async(dispatch_get_main_queue(), ^{
                            [detailWebView removeFromSuperview];
                        });
                    }
                    gFlyActive = true;
                    gFlyT = 0.0f;
                    gFlyStartTarget = gFocusTarget;
                    gFlyGoalTarget = nodes[best].pos;
                    gFlyStartDist = gDist;
                    gFlyGoalDist = 1.2f;
                }
            }
        }

        double nowT = glfwGetTime();
        float dt = (float)(nowT - last);
        last = nowT;
        dt = clampf(dt, 0.0f, 0.033f);

        // ─── Debug state push (every 12 frames) ───
        if (gDebugVisible && frameCount % 12 == 0) {
            std::string dj = "{";
            dj += "\"yaw\":" + std::to_string(gYaw) + ",";
            dj += "\"pitch\":" + std::to_string(gPitch) + ",";
            dj += "\"dist\":" + std::to_string(gDist) + ",";
            dj += "\"viewMode\":" + std::to_string(gViewMode) + ",";
            dj += "\"focusIdx\":" + std::to_string(gFocusIdx) + ",";
            dj += "\"flyActive\":" + std::string(gFlyActive ? "true" : "false") + ",";
            dj += "\"showHUD\":" + std::string(gShowHUD ? "true" : "false") + ",";
            dj += "\"skipIntroWave\":" + std::string(gSkipIntroWave ? "true" : "false") + ",";
            dj += "\"freeCam\":" + std::string(gFreeCam ? "true" : "false") + ",";
            dj += "\"blockDebug\":" + std::string(gBlockDebugColor ? "true" : "false") + ",";
            dj += "\"err\":[" + std::to_string(gOutErr[0]) + "," + std::to_string(gOutErr[1]) + "," + std::to_string(gOutErr[2]) + "," + std::to_string(gOutErr[3]) + "],";
            dj += "\"clusterCount\":" + std::to_string(gClusters.size()) + ",";
            dj += "\"nodeCount\":" + std::to_string(nodes.size()) + ",";
            dj += "\"fps\":" + std::to_string((int)(1.0f / std::max(dt, 0.001f))) + ",";
            dj += "\"frame\":" + std::to_string(frameCount) + ",";
            dj += "\"clusters\":[";
            for (size_t ci = 0; ci < gClusters.size(); ++ci) {
                auto& cg = gClusters[ci];
                if (ci > 0) dj += ",";
                dj += "{\"id\":\"" + cg.id + "\",";
                dj += "\"r\":" + std::to_string(cg.centerColor.r) + ",";
                dj += "\"g\":" + std::to_string(cg.centerColor.g) + ",";
                dj += "\"b\":" + std::to_string(cg.centerColor.b) + ",";
                dj += "\"ox\":" + std::to_string(cg.offset.x) + ",";
                dj += "\"oz\":" + std::to_string(cg.offset.z) + "}";
            }
            dj += "]}";
            NSString* js = [NSString stringWithFormat:@"updateDebug(%s)", dj.c_str()];
            dispatch_async(dispatch_get_main_queue(), ^{
                [debugWebView evaluateJavaScript:js completionHandler:nil];
            });
        }

        // ─── Debug action handler ───
        if (debugHandler.actionPending) {
            debugHandler.actionPending = NO;
            std::string jsonStr = [debugHandler.actionJSON UTF8String] ?: "";
            if (!jsonStr.empty()) {
                try {
                    auto msg = nlohmann::json::parse(jsonStr);
                    std::string action = msg.value("action", "");
                    int ci = msg.value("ci", -1);
                    if (action == "triggerReload" && ci >= 0 && ci < (int)gClusters.size()) {
                        if (gClusters[(size_t)ci].liveReload)
                            reloadClusterInPlace(ci);
                        else
                            std::cout << "[Debug] Cluster " << ci << " is not live-reloadable\n";
                    }
                    else if (action == "setViewMode") {
                        int mode = msg.value("mode", 0);
                        mode = std::max(0, std::min(2, mode));
                        gViewMode = mode;
                        if (gViewMode == 0) {
                            gPitchTarget = gCfg.initPitch;
                            gPitchSide   = gPitchTarget;
                        } else {
                            gPitchTarget = 0.0f;
                            gPitchSide   = 0.0f;
                        }
                        std::cout << "[Debug] ViewMode → " << gViewMode << "\n";
                    }
                    else if (action == "toggleHUD") {
                        bool show = msg.value("show", true);
                        gShowHUD = show;
                        std::cout << "[Debug] HUD " << (gShowHUD ? "ON" : "OFF") << "\n";
                    }
                    else if (action == "skipIntroWave") {
                        gSkipIntroWave = msg.value("skip", false);
                        if (gSkipIntroWave) {
                            for (auto& cg : gClusters) cg.waveT = -1.0f;
                        }
                        // Persist to config.json
                        try {
                            nlohmann::json cj;
                            std::ifstream cin("config.json");
                            if (cin.is_open()) { cin >> cj; cin.close(); }
                            cj["skipIntroWave"] = gSkipIntroWave;
                            std::ofstream cout("config.json");
                            if (cout.is_open()) { cout << cj.dump(2); cout.close(); }
                        } catch (...) {}
                        std::cout << "[Debug] SkipIntroWave " << (gSkipIntroWave ? "ON" : "OFF") << "\n";
                    }
                    else if (action == "toggleFreeCam") {
                        gFreeCam = msg.value("on", false);
                        if (gFreeCam) {
                            // Initialize free cam at current orbit camera position
                            glm::vec3 tgt = (gFocusIdx >= 0 ? gFocusTarget : gDefaultTarget);
                            glm::vec3 off;
                            off.x = std::cos(gYaw)*std::cos(gPitch)*gDist;
                            off.y = std::sin(gPitch)*gDist;
                            off.z = std::sin(gYaw)*std::cos(gPitch)*gDist;
                            gFreeCamPos = tgt + off;
                            gFreeCamYaw = gYaw + 3.14159f; // look toward target
                            gFreeCamPitch = -gPitch;
                        }
                        std::cout << "[Debug] FreeCam " << (gFreeCam ? "ON" : "OFF") << "\n";
                    }
                    else if (action == "toggleBlockDebug") {
                        gBlockDebugColor = msg.value("on", false);
                        std::cout << "[Debug] BlockDebugColor " << (gBlockDebugColor ? "ON" : "OFF") << "\n";
                    }
                    else if (action == "setErr") {
                        int idx = msg.value("idx", 0);
                        float val = msg.value("val", 0.05f);
                        if (idx >= 0 && idx < 4) gOutErr[idx] = val;
                        std::cout << "[Debug] err[" << idx << "] = " << val << "\n";
                    }
                    else if (action == "reloadWorld") {
                        gOutReady = false;
                        std::cout << "[Debug] World reload requested\n";
                    }
                } catch (const std::exception& e) {
                    std::cerr << "[Debug] JSON parse error: " << e.what() << "\n";
                }
            }
        }

        // Hot-reload config
        if (gCfgWatcher.checkForChanges(nowT)) {
            gCfg = loadConfig("config.json");
            std::cerr << "[HotReload] Config reloaded. cfg.clusters=" << gCfg.clusters.size()
                      << " gClusters=" << gClusters.size() << "\n";

            // ─── Dynamic cluster add: detect new clusters in config ───
            if (gCfg.clusters.size() > gClusters.size()) {
                size_t oldCount = gClusters.size();
                for (size_t ci = oldCount; ci < gCfg.clusters.size(); ++ci) {
                    const auto& cc = gCfg.clusters[ci];

                    // Load data file (news-format JSON)
                    std::cerr << "[HotAdd] Loading cluster ci=" << ci << " id=" << cc.id
                              << " dataFile=" << cc.dataFile << "\n";
                    NewsData freshData = loadNewsData(cc.dataFile);
                    if (freshData.categories.empty()) {
                        std::cerr << "[HotAdd] Cluster " << cc.id << ": no data in "
                                  << cc.dataFile << ", skip\n";
                        continue;
                    }

                    // Auto-place: collect existing offsets
                    std::vector<glm::vec3> placed;
                    for (const auto& cg : gClusters) placed.push_back(cg.offset);
                    float minSep = cc.polygonRadius * 2.5f;
                    glm::vec3 offset = cc.autoOffset
                        ? autoPlaceCluster((int)ci, (int)gCfg.clusters.size(), 18.0f, minSep, placed)
                        : cc.offset;

                    // Build cluster layout
                    int numCats = (int)freshData.categories.size();
                    std::vector<int> brCounts((size_t)numCats);
                    std::vector<glm::vec3> brColors((size_t)numCats);
                    for (int k = 0; k < numCats; ++k) {
                        brCounts[(size_t)k] = (int)freshData.categories[(size_t)k].branches.size();
                        brColors[(size_t)k] = freshData.categories[(size_t)k].color;
                    }
                    ClusterLayout cl = buildCluster(
                        numCats, brCounts, brColors,
                        cc.centerColor, offset,
                        cc.polygonRadius, gCfg.rMin, gCfg.rMax, gCfg.spreadDeg,
                        nodes, adj, edges);

                    // Metadata — polygon nodes
                    for (int k = 0; k < numCats; ++k) {
                        NodeEconMeta meta;
                        meta.clusterIdx = (int)ci;
                        meta.categoryIdx = k;
                        meta.id = freshData.categories[(size_t)k].id;
                        meta.summary_3d = freshData.categories[(size_t)k].summary_3d;
                        nodeEcon.push_back(meta);
                        gCfg.nodeNames[cl.firstIdx + k] = freshData.categories[(size_t)k].name;
                    }
                    // Center
                    nodeEcon.push_back({freshData.center.id, freshData.center.summary_3d, "", "", "", -1, -1, (int)ci});
                    gCfg.nodeNames[cl.centerIdx] = freshData.center.name;
                    // Branch nodes
                    for (int pi = 0; pi < numCats; ++pi) {
                        for (int k = 0; k < cl.branchCount[(size_t)pi]; ++k) {
                            int idx = cl.branchStart[(size_t)pi] + k;
                            int brScore = 1;
                            if (k < (int)freshData.categories[(size_t)pi].branches.size())
                                brScore = freshData.categories[(size_t)pi].branches[(size_t)k].score;
                            float scoreBright = 0.55f + (float)(brScore - 1) / 9.0f * 0.60f;
                            nodes[(size_t)idx].col = glm::clamp(
                                freshData.categories[(size_t)pi].color * scoreBright, 0.0f, 1.0f);
                            NodeEconMeta meta;
                            meta.clusterIdx = (int)ci;
                            meta.categoryIdx = pi;
                            meta.branchIdx = k;
                            if (k < (int)freshData.categories[(size_t)pi].branches.size()) {
                                const auto& br = freshData.categories[(size_t)pi].branches[(size_t)k];
                                meta.id = br.id; meta.summary_3d = br.summary_3d;
                                meta.value = br.value; meta.trend = br.trend; meta.score = br.score;
                                gCfg.nodeNames[idx] = br.source.empty() ? br.name : br.source;
                            }
                            nodeEcon.push_back(meta);
                        }
                    }

                    // Register ClusterGroup
                    ClusterGroup cg;
                    cg.id = cc.id; cg.title = cc.title.empty() ? freshData.title : cc.title;
                    cg.dataFile = cc.dataFile;
                    cg.centerColor = cc.centerColor; cg.offset = offset;
                    cg.liveReload = cc.liveReload;
                    cg.autoFetchScript = cc.autoFetchScript;
                    cg.polygonRadius = cc.polygonRadius;
                    cg.layout = cl;
                    if (cg.liveReload) {
                        cg.nextAutoUpdate = nowT + kNewsInterval;
                        struct stat nst;
                        if (stat(cg.dataFile.c_str(), &nst) == 0) cg.lastMtime = nst.st_mtime;
                    }
                    cg.waveT = 0.0f; // trigger wave animation
                    gClusters.push_back(cg);

                    std::cerr << "[HotAdd] Cluster '" << cc.id << "' added — "
                              << numCats << " cats, " << cl.totalNodes << " nodes, offset ("
                              << offset.x << "," << offset.y << "," << offset.z << ")\n";
                }

                // Rebuild lookup + glow timers
                gClusterIds.clear();
                for (const auto& cg : gClusters) gClusterIds.push_back(cg.id);
                nodeGlowTimer.resize(nodes.size(), 0.0f);

                // Resize CPU buffers & re-upload VBO
                pointDyn.resize(nodes.size() * 8, 0.0f);
                glBindBuffer(GL_ARRAY_BUFFER, vboP);
                glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(pointDyn.size() * sizeof(float)),
                             nullptr, GL_DYNAMIC_DRAW);
                // lineDyn is rebuilt every frame, no resize needed

                std::cerr << "[HotAdd] Total clusters: " << gClusters.size()
                          << ", total nodes: " << nodes.size() << "\n";
            }
        }

        // Save view preset (Shift+1..4)
        if (gPresetSavePending) {
            gPresetSavePending = false;
            ViewPreset vp;
            vp.yaw      = gYaw;
            vp.pitch    = gPitch;
            vp.dist     = gDist;
            vp.viewMode = gViewMode;
            vp.note     = "User saved";
            gCfg.viewPresets[gPresetSaveKey] = vp;
            // Write to config.json
            try {
                nlohmann::json cj;
                std::ifstream cin("config.json");
                if (cin.is_open()) { cin >> cj; cin.close(); }
                nlohmann::json pj;
                pj["yaw"]      = vp.yaw;
                pj["pitch"]    = vp.pitch;
                pj["dist"]     = vp.dist;
                pj["viewMode"] = vp.viewMode;
                pj["note"]     = vp.note;
                cj["viewPresets"][gPresetSaveKey] = pj;
                std::ofstream cout("config.json");
                if (cout.is_open()) { cout << cj.dump(2); cout.close(); }
                std::cout << "[Preset] Saved slot " << gPresetSaveKey << std::endl;
            } catch (const std::exception& e) {
                std::cerr << "[Preset] Save failed: " << e.what() << std::endl;
            }
        }

        // ─── News auto-update ───

        // Wave animation tick (per-cluster)
        for (auto& cg : gClusters) {
            if (cg.waveT >= 0.0f) {
                cg.waveT += dt;
                if (cg.waveT > 5.0f) cg.waveT = -1.0f;
            }
        }

        // Auto-fetch for live-reload clusters
        for (size_t ci = 0; ci < gClusters.size(); ++ci) {
            auto& cg = gClusters[ci];
            if (!cg.liveReload || cg.nextAutoUpdate <= 0) continue;
            if (nowT >= cg.nextAutoUpdate) {
                cg.nextAutoUpdate = nowT + kNewsInterval;
                cg.waveT = 0.0f;
                if (!cg.autoFetchScript.empty())
                    triggerFetchScript(cg.autoFetchScript);
                else if (ci == 1) triggerNewsFetch(); // legacy news fallback
                std::cout << "[" << cg.id << "] Auto-refresh wave triggered\n";
            }
        }

        // Per-cluster mtime polling (0.5s interval)
        for (size_t ci = 0; ci < gClusters.size(); ++ci) {
            auto& cg = gClusters[ci];
            if (!cg.liveReload) continue;
            if (nowT - cg.lastMtimeCheck < 0.5) continue;
            cg.lastMtimeCheck = nowT;
            struct stat nst;
            if (stat(cg.dataFile.c_str(), &nst) == 0) {
                if (cg.lastMtime != 0 && nst.st_mtime > cg.lastMtime) {
                    reloadClusterInPlace((int)ci);
                }
                cg.lastMtime = nst.st_mtime;
            }
        }

        // Write news_status.json (viewer.html timer polling)
        writeNewsStatus(nowT);

        // Handle manual refresh request from viewer.html refresh button (targets news cluster)
        if (refreshHandler.refreshRequested) {
            refreshHandler.refreshRequested = NO;
            if (gClusters.size() > 1) {
                gClusters[1].nextAutoUpdate = nowT + kNewsInterval;
                gClusters[1].waveT = 0.0f;
            }
            triggerNewsFetch();
            std::cout << "[News] Manual refresh — wave triggered\n";
        }

        // Far-zoom dissolve controller (gDist >= motherZoom)
        const bool farZoom = (gDist >= gCfg.motherZoom);
        const float motherSpeed = 1.0f / 0.60f; // seconds to fully fade
        gMotherBlend += (farZoom ? +1.0f : -1.0f) * dt * motherSpeed;
        gMotherBlend = clampf(gMotherBlend, 0.0f, 1.0f);

        // --------------------------------------------------
        // Smooth camera fly-to (accel -> vmax -> brake)
        // --------------------------------------------------
        if(gFlyActive){
            float flyDur = gCfg.flyDuration > 1e-6f ? gCfg.flyDuration : 0.85f;
            gFlyT += (flyDur <= 1e-6f ? 1.0f : (dt / flyDur));
            float e = easeInOut(gFlyT);
            gFocusTarget = glm::mix(gFlyStartTarget, gFlyGoalTarget, e);
            gDist        = gFlyStartDist + (gFlyGoalDist - gFlyStartDist) * e;

            // Interpolate yaw/pitch for preset fly-to
            if (gFlyInterpolateCam) {
                gYaw         = gFlyStartYaw   + (gFlyGoalYaw   - gFlyStartYaw)   * e;
                gPitch       = gFlyStartPitch + (gFlyGoalPitch - gFlyStartPitch) * e;
                gPitchTarget = gPitch;
                gPitchSide   = gPitch;
            }

            if(gFlyT >= 1.0f){
                gFlyActive = false;
                gFlyT = 1.0f;
                gFocusTarget = gFlyGoalTarget;
                gDist = gFlyGoalDist;
                if (gFlyInterpolateCam) {
                    gYaw         = gFlyGoalYaw;
                    gPitch       = gFlyGoalPitch;
                    gPitchTarget = gFlyGoalPitch;
                    gPitchSide   = gFlyGoalPitch;
                    gFlyInterpolateCam = false;
                }
            }
        }

        // Smooth pitch lerp towards target (for view mode transitions)
        {
            float diff = gPitchTarget - gPitch;
            float step = diff * clampf(dt * 6.0f, 0.0f, 1.0f);
            gPitch += step;
        }

        // Auto camera drift (mouse drag overrides)
        if (!gDragging) {
            if (gViewMode == 0) {
                // TOP: yaw spins, pitch sways gently above nodes
                gYaw += dt * gCfg.spinSpeed;
                float swayedTarget = gCfg.initPitch + std::sin((float)nowT * 0.6f) * gCfg.pitchSway;
                gPitchTarget = clampf(swayedTarget, -1.2f, 1.2f);
            } else if (gViewMode == 1) {
                // SIDE: yaw spins, pitch stays at 0 (eye-level)
                gYaw += dt * gCfg.spinSpeed;
            } else {
                // PERP: yaw drives vertical orbit (XY plane), disc flips l ↔ O
                gYaw += dt * gCfg.spinSpeed;
            }
        }

        // Keep layout perfectly rigid (no drift)
        for (const auto& cg : gClusters) {
            if (cg.layout.centerIdx >= 0 && cg.layout.centerIdx < (int)nodes.size())
                nodes[(size_t)cg.layout.centerIdx].pos = cg.offset;
        }

        // Scene fade alpha (during WebView → OpenGL transition)
        const float sceneFade = gWebViewVisible ? 0.0f : gSceneFadeIn;

        // Tick per-node glow timers
        for (int i = 0; i < (int)nodeGlowTimer.size(); i++) {
            if (nodeGlowTimer[i] > 0.0f) nodeGlowTimer[i] -= dt;
        }

        // Rebuild point buffer (positions + colors + score size, with glow overlay for updated nodes)
        for (int i = 0; i < (int)nodes.size(); i++) {
            size_t base = (size_t)i * 8;
            pointDyn[base + 0] = nodes[i].pos.x;
            pointDyn[base + 1] = nodes[i].pos.y;
            pointDyn[base + 2] = nodes[i].pos.z;

            glm::vec3 col = nodes[i].col;
            if (i < (int)nodeGlowTimer.size() && nodeGlowTimer[i] > 0.0f) {
                // Pulsing white-gold glow that fades over 3.5 seconds
                float t = nodeGlowTimer[i] / 3.5f; // 1.0 → 0.0
                float pulse = 0.5f + 0.5f * std::sin((float)nowT * 6.0f); // rapid pulse
                float intensity = t * (0.6f + 0.4f * pulse);
                glm::vec3 glowCol(1.0f, 0.95f, 0.7f); // warm white-gold
                col = glm::mix(col, glowCol, intensity);
            }

            pointDyn[base + 3] = col.r;
            pointDyn[base + 4] = col.g;
            pointDyn[base + 5] = col.b;
            pointDyn[base + 6] = sceneFade;

            // Score-based size multiplier
            float sizeMul = 1.0f;
            if (i < (int)nodeEcon.size() && nodeEcon[i].clusterIdx >= 0 && nodeEcon[i].branchIdx >= 0) {
                int ci = nodeEcon[i].clusterIdx;
                if (ci < (int)gClusters.size() && gClusters[(size_t)ci].liveReload) {
                    int sc = nodeEcon[i].score;
                    sizeMul = 0.6f + (float)(sc - 1) / 9.0f * 1.0f;
                }
            }
            pointDyn[base + 7] = sizeMul;
        }

        // Rebuild line buffer (variable size: incident edges get subdivided for electricity effect)
        lineDyn.clear();
        {
            const float kBrightAlpha = 0.55f * sceneFade;
            const float kDimAlpha    = 0.20f * sceneFade;
            const glm::vec3 tronBlue(0.0f/255.f, 229.f/255.f, 255.f/255.f);

            // Electricity pulse parameters
            const int   ELEC_SEGS       = 12;
            const float ELEC_SPEED      = 1.8f;
            const float ELEC_TRAIL_FALL = 4.0f;
            const float ELEC_HEAD_SHARP = 25.0f;
            const float ELEC_GLOW       = 0.45f;
            const float elecPulse = std::fmod((float)nowT * ELEC_SPEED, 1.0f);

            // Tree-based edge highlighting using variable-count branch lookup.
            // Structure: Center(5) → Base(0-4) → Branches (variable count per parent).
            // Parent P owns branches [branchStart[P], branchStart[P] + branchCount[P]).

            // Helper lambda: draw electricity segments
            auto drawElecSegments = [&](glm::vec3 pFrom, glm::vec3 pTo,
                                        const glm::vec3& col, float tGlobalStart, float tGlobalEnd) {
                for (int s = 0; s < ELEC_SEGS; s++) {
                    float t0 = (float)s / (float)ELEC_SEGS;
                    float t1 = (float)(s + 1) / (float)ELEC_SEGS;
                    float tMid = (t0 + t1) * 0.5f;
                    float tGlobal = tGlobalStart + tMid * (tGlobalEnd - tGlobalStart);

                    float behind = elecPulse - tGlobal;
                    if (behind < -0.5f) behind += 1.0f;
                    if (behind >  0.5f) behind -= 1.0f;

                    float glow;
                    if (behind >= 0.0f)
                        glow = std::exp(-behind * ELEC_TRAIL_FALL);
                    else
                        glow = std::exp(behind * ELEC_HEAD_SHARP);

                    float segAlpha = kBrightAlpha + glow * ELEC_GLOW;
                    glm::vec3 segCol = glm::mix(col, tronBlue, glow * 0.6f);

                    glm::vec3 p0 = glm::mix(pFrom, pTo, t0);
                    glm::vec3 p1 = glm::mix(pFrom, pTo, t1);

                    lineDyn.insert(lineDyn.end(), {
                        p0.x, p0.y, p0.z, segCol.r, segCol.g, segCol.b, segAlpha,
                        p1.x, p1.y, p1.z, segCol.r, segCol.g, segCol.b, segAlpha
                    });
                }
            };

            for (size_t e = 0; e < edges.size(); e++) {
                int a = edges[e].first;
                int b = edges[e].second;
                glm::vec3 mid = 0.5f * (nodes[a].col + nodes[b].col);

                if (gFocusIdx < 0) {
                    lineDyn.insert(lineDyn.end(), {
                        nodes[a].pos.x, nodes[a].pos.y, nodes[a].pos.z, mid.r, mid.g, mid.b, kBrightAlpha,
                        nodes[b].pos.x, nodes[b].pos.y, nodes[b].pos.z, mid.r, mid.g, mid.b, kBrightAlpha
                    });
                    continue;
                }

                // --- Tree edge classification ---
                // depth 0 = direct connection to focused node
                // depth 1 = second-level (base→branch when center focused)
                // -1 = not highlighted
                int depth = -1;
                bool incident = (a == gFocusIdx) || (b == gFocusIdx);

                // Find which cluster owns the focused node
                const ClusterLayout* pOwner = nullptr;
                for (const auto& cg : gClusters) {
                    if (cg.layout.isInCluster(gFocusIdx)) { pOwner = &cg.layout; break; }
                }

                if (incident) {
                    depth = 0;
                } else if (pOwner && pOwner->isCenter(gFocusIdx)) {
                    // Center focused: highlight ALL parent→branch edges in this cluster
                    for (int pi = 0; pi < pOwner->numCategories; ++pi) {
                        int parent = pOwner->firstIdx + pi;
                        if (a == parent || b == parent) {
                            int other = (a == parent) ? b : a;
                            int brS = pOwner->branchStart[(size_t)pi];
                            int brE = brS + pOwner->branchCount[(size_t)pi];
                            if (other >= brS && other < brE) { depth = 1; break; }
                        }
                    }
                } else if (pOwner && pOwner->isPolygon(gFocusIdx)) {
                    // Polygon node focused: incident edges already caught above
                }

                if (depth >= 0) {
                    // Determine flow direction (outward from focused node)
                    glm::vec3 pFrom, pTo;
                    float gStart, gEnd;

                    bool isCenterFocused = pOwner && pOwner->isCenter(gFocusIdx);
                    if (isCenterFocused && depth == 0) {
                        // Center → base: first half of pulse
                        pFrom = nodes[gFocusIdx].pos;
                        pTo   = (a == gFocusIdx) ? nodes[b].pos : nodes[a].pos;
                        gStart = 0.0f; gEnd = 0.5f;
                    } else if (isCenterFocused && depth == 1) {
                        // Base → branch: second half of pulse
                        // The "base" node is the one with lower index in its group
                        if (a < b) { pFrom = nodes[a].pos; pTo = nodes[b].pos; }
                        else        { pFrom = nodes[b].pos; pTo = nodes[a].pos; }
                        gStart = 0.5f; gEnd = 1.0f;
                    } else {
                        // Direct incident (base/branch focused): full pulse
                        pFrom = nodes[gFocusIdx].pos;
                        pTo   = (a == gFocusIdx) ? nodes[b].pos : nodes[a].pos;
                        gStart = 0.0f; gEnd = 1.0f;
                    }

                    drawElecSegments(pFrom, pTo, mid, gStart, gEnd);
                } else {
                    // Dim
                    lineDyn.insert(lineDyn.end(), {
                        nodes[a].pos.x, nodes[a].pos.y, nodes[a].pos.z, mid.r, mid.g, mid.b, kDimAlpha,
                        nodes[b].pos.x, nodes[b].pos.y, nodes[b].pos.z, mid.r, mid.g, mid.b, kDimAlpha
                    });
                }
            }
        }

        // Upload dynamic buffers
        glBindBuffer(GL_ARRAY_BUFFER, vboP);
        glBufferSubData(GL_ARRAY_BUFFER, 0, pointDyn.size() * sizeof(float), pointDyn.data());
        glBindBuffer(GL_ARRAY_BUFFER, vboL);
        glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(lineDyn.size() * sizeof(float)), lineDyn.data(), GL_DYNAMIC_DRAW);
        glBindBuffer(GL_ARRAY_BUFFER, 0);

        // ── Resize FBOs if window size changed ──
        if (gW != prevFBOW || gH != prevFBOH) {
            destroyFBO(hdrFBO);
            destroyFBO(bloomFBO[0]); destroyFBO(bloomFBO[1]);
            destroyFBO(fxaaFBO);
            hdrFBO = createFBO(gW, gH, GL_RGBA16F, true);
            bloomFBO[0] = createFBO(gW/2, gH/2, GL_RGBA16F, false);
            bloomFBO[1] = createFBO(gW/2, gH/2, GL_RGBA16F, false);
            fxaaFBO = createFBO(gW, gH, GL_RGBA8, false);
            prevFBOW = gW; prevFBOH = gH;
        }

        // ════════════ BEGIN SCENE RENDER → HDR FBO ════════════
        glBindFramebuffer(GL_FRAMEBUFFER, hdrFBO.fbo);
        glViewport(0, 0, gW, gH);

        // Dark outlands background, tinted by lightning flash
        {
            float fl = lightningFlash * 0.3f; // subtle background response
            glClearColor(0.02f + fl * 0.05f, 0.02f + fl * 0.08f, 0.035f + fl * 0.12f, 1.0f);
        }
        glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);

        // MVP (mouse-driven orbit camera OR free camera)
        float aspect = (float)gW / (float)gH;
        glm::mat4 proj = glm::perspective(glm::radians(60.0f), aspect, 0.01f, 500.0f);

        glm::vec3 camPos;
        glm::mat4 view;

        if (gFreeCam) {
            // --- Free camera: WASD + Space/Ctrl movement ---
            float spd = gFreeCamSpeed * dt;
            if (glfwGetKey(window, GLFW_KEY_LEFT_SHIFT) == GLFW_PRESS) spd *= 4.0f;
            // Horizontal forward/right (ignore pitch for movement)
            glm::vec3 fwdH(sinf(gFreeCamYaw), 0.0f, cosf(gFreeCamYaw));
            glm::vec3 rightH(cosf(gFreeCamYaw), 0.0f, -sinf(gFreeCamYaw));

            if (glfwGetKey(window, GLFW_KEY_W) == GLFW_PRESS) gFreeCamPos += fwdH * spd;
            if (glfwGetKey(window, GLFW_KEY_S) == GLFW_PRESS) gFreeCamPos -= fwdH * spd;
            if (glfwGetKey(window, GLFW_KEY_A) == GLFW_PRESS) gFreeCamPos += rightH * spd;
            if (glfwGetKey(window, GLFW_KEY_D) == GLFW_PRESS) gFreeCamPos -= rightH * spd;
            if (glfwGetKey(window, GLFW_KEY_SPACE) == GLFW_PRESS) gFreeCamPos.y += spd;
            if (glfwGetKey(window, GLFW_KEY_LEFT_CONTROL) == GLFW_PRESS) gFreeCamPos.y -= spd;

            // Look direction from yaw/pitch
            glm::vec3 lookDir(
                cosf(gFreeCamPitch) * sinf(gFreeCamYaw),
                sinf(gFreeCamPitch),
                cosf(gFreeCamPitch) * cosf(gFreeCamYaw));
            camPos = gFreeCamPos;
            view = glm::lookAt(camPos, camPos + lookDir, glm::vec3(0, 1, 0));
        } else {
            // --- Orbit camera ---
            glm::vec3 target = (gFocusIdx >= 0 ? gFocusTarget : gDefaultTarget);
            if(gFocusIdx < 0 && !gFlyActive){
                gFocusTarget = gDefaultTarget;
            }
            if(gFocusIdx >= 0 && !gFlyActive) gFocusTarget = nodes[gFocusIdx].pos;

            glm::vec3 offset;
            glm::vec3 upVec;

            if (gViewMode == 2) {
                offset.x = std::cos(gYaw) * gDist;
                offset.y = std::sin(gYaw) * gDist;
                offset.z = 0.0f;
                upVec = glm::vec3(0.0f, 0.0f, 1.0f);
            } else {
                offset.x = std::cos(gYaw) * std::cos(gPitch) * gDist;
                offset.y = std::sin(gPitch) * gDist;
                offset.z = std::sin(gYaw) * std::cos(gPitch) * gDist;
                if (std::abs(gPitch) > 1.4f) {
                    float sign = (gPitch > 0.0f) ? -1.0f : 1.0f;
                    upVec = glm::vec3(std::cos(gYaw) * sign, 0.0f, std::sin(gYaw) * sign);
                } else {
                    upVec = glm::vec3(0, 1, 0);
                }
            }

            camPos = target + offset
                + glm::vec3(gCfg.camOffsetX, gCfg.camOffsetY, gCfg.camOffsetZ);
            view = glm::lookAt(camPos, target, upVec);
        }

        glm::mat4 mvp = proj * view;

        // --- Sky Glow: distant city light pollution in the sky ---
        // Render FIRST after clear, as background atmospheric effect
        {
            glm::mat4 invVP = glm::inverse(proj * view);
            glm::vec3 cityDirW = glm::normalize(glm::vec3(1.0f, 0.0f, 0.0f));

            glDepthMask(GL_FALSE);
            glDisable(GL_DEPTH_TEST);
            glBlendFunc(GL_SRC_ALPHA, GL_ONE);  // additive onto dark background

            glUseProgram(progSkyGlow);
            glUniformMatrix4fv(glGetUniformLocation(progSkyGlow, "uInvVP"), 1, GL_FALSE, glm::value_ptr(invVP));
            glUniform3fv(glGetUniformLocation(progSkyGlow, "uCityDirW"), 1, glm::value_ptr(cityDirW));
            glUniform1f(glGetUniformLocation(progSkyGlow, "uTime"), (float)nowT);
            glUniform1f(glGetUniformLocation(progSkyGlow, "uLightningFlash"), lightningFlash);

            glBindVertexArray(vaoSkyQuad);
            glDrawArrays(GL_TRIANGLES, 0, 6);
            glBindVertexArray(0);

            glEnable(GL_DEPTH_TEST);
            glDepthMask(GL_TRUE);
            glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        }

        // --------------------------------------------------
        // Build TRON-ish labels above nodes (billboarded)
        // - When a node is focused, bring its label DOWN (toward screen center)
        // - Add a simple dissolve: world labels fade out, focused label fades in
        // --------------------------------------------------
        // Use camera basis from the view matrix to avoid mirrored / flipped glyphs.
        glm::mat4 invView = glm::inverse(view);
        glm::vec3 camRight = glm::normalize(glm::vec3(invView[0]));
        glm::vec3 camUp    = glm::normalize(glm::vec3(invView[1]));
        // Forward pointing from camera into the scene
        glm::vec3 fwdCam   = -glm::normalize(glm::vec3(invView[2]));

        // Global stabilization: ensure +right goes to screen +X and +up goes to screen +Y
        {
            glm::vec3 ref = gFreeCam ? gFreeCamPos : (gFocusIdx >= 0 ? gFocusTarget : gDefaultTarget);
            glm::vec4 A = mvp * glm::vec4(ref, 1.0f);
            if (A.w > 0.0f) {
                glm::vec2 aN = glm::vec2(A.x, A.y) / A.w;

                glm::vec4 B = mvp * glm::vec4(ref + camRight * 0.5f, 1.0f);
                if (B.w > 0.0f) {
                    glm::vec2 bN = glm::vec2(B.x, B.y) / B.w;
                    if (bN.x < aN.x) camRight = -camRight;
                }

                glm::vec4 C = mvp * glm::vec4(ref + camUp * 0.5f, 1.0f);
                if (C.w > 0.0f) {
                    glm::vec2 cN = glm::vec2(C.x, C.y) / C.w;
                    if (cN.y < aN.y) camUp = -camUp;
                }
            }
        }

        // Cache label anchors per node so we can draw thin leader-lines (label -> node)
        std::vector<glm::vec3> labelAnchor;
        labelAnchor.assign(nodes.size(), glm::vec3(0.0f));

        // -----------------------------
        // HUD: show current zoom strength (gDist) at top-right
        // NOTE: previous placement used aspect-only offsets and could go out of frustum.
        // We now place using the camera frustum extents at a fixed depth.
        // Controlled by gShowHUD — togglable from debug panel.
        // -----------------------------
        glm::vec3 hudAnchor(0.0f);
        float hudScale = 0.0f;
        std::string hudText;
        if (gShowHUD) {
            std::ostringstream hudSS;
            const char* modeStr = (gViewMode == 0) ? "TOP" : (gViewMode == 1) ? "SIDE" : "PERP";
            hudSS << "ZOOM " << std::fixed << std::setprecision(2) << gDist
                  << "  " << modeStr;
            hudText = hudSS.str();

            // Place HUD in front of the camera and offset towards the top-right of the view.
            // Use frustum extents: at depth d, visible half-height is d*tan(fov/2).
            const float fovDeg = 60.0f;
            float tanHalf = std::tan(glm::radians(fovDeg * 0.5f));

            float hudDepth = 1.8f; // distance in front of camera
            float halfH = hudDepth * tanHalf;
            float halfW = halfH * aspect;

            // Keep inside the frustum with a small margin.
            float hudX = halfW * 0.72f; // pull in from the right edge
            float hudY = halfH * 0.76f; // pull down from the top edge

            hudAnchor = camPos + fwdCam * hudDepth + camRight * hudX + camUp * hudY;
            hudScale = 0.052f * hudDepth;
        }

        std::vector<float> textGlow;
        std::vector<float> textStroke;
        textGlow.reserve(4096);
        textStroke.reserve(4096);

        // Bitmap font vertex buffer (9 floats/vert: pos3+uv2+color4)
        std::vector<float> bmpTextVerts;
        if (gUseBitmapFont) bmpTextVerts.reserve(8192);

        // Tron-blue stroke color similar to HTML (--tron-stroke: rgba(187,230,246,0.95))
        const glm::vec3 tronRGB(187.0f/255.0f, 230.0f/255.0f, 246.0f/255.0f);

        // HUD (controlled by gShowHUD, not affected by focus dissolve)
        if (gShowHUD) {
            if (gUseBitmapFont && bmpFont.ready) {
                bmpFont.appendText(bmpTextVerts, hudText, hudAnchor, camRight, camUp,
                                   hudScale * 0.9f, tronRGB.r, tronRGB.g, tronRGB.b, 0.95f);
            } else {
                glm::vec4 hudGlow(tronRGB, 0.22f);
                glm::vec4 hudStroke(tronRGB, 0.95f);
                appendLabelLines(textGlow,  hudText, hudAnchor, camRight, camUp, hudScale * 1.06f, hudGlow);
                appendLabelLines(textStroke, hudText, hudAnchor, camRight, camUp, hudScale,        hudStroke);
            }
        }


        // Dissolve control:
        // - Focus mode: emphasize focused label slightly.
        // - Far zoom (gDist >= motherZoom): fade node labels OUT, fade center title IN.
        float focusBlend = 0.0f;
        if (gFocusIdx >= 0) {
            focusBlend = gFlyActive ? easeInOut(gFlyT) : 1.0f;
        }

        // Node label alpha multiplier (0..1). When far zoom, this goes to 0.
        const float nodeLabelMul = (1.0f - gMotherBlend) * sceneFade;

        // Keep other labels visible; only the focused label ramps in stronger.
        float othersMul = 1.0f * nodeLabelMul;
        float focusMul  = (gFocusIdx >= 0) ? ((0.20f + 0.80f * focusBlend) * nodeLabelMul) : (1.0f * nodeLabelMul);

        // labels: Node 1..Node 6, with center node as NODE 1, others shifted accordingly
        if (nodeLabelMul > 0.001f) {
            for(int i=0;i<(int)nodes.size();i++){
                int displayNumber = i + 1;
                for (const auto& cg : gClusters) {
                    if (cg.layout.isCenter(i))  { displayNumber = 1; break; }
                    if (cg.layout.isPolygon(i)) { displayNumber = cg.layout.polygonLocalIdx(i) + 2; break; }
                }

                // Config-driven label: check nodeNames map, fall back to default
                std::string label;
                auto nameIt = gCfg.nodeNames.find(i);
                if (nameIt != gCfg.nodeNames.end()) {
                    label = nameIt->second;
                } else {
                    label = "NODE " + std::to_string(displayNumber);
                }

                glm::vec3 npos = nodes[i].pos;
                float dcam = glm::length(camPos - npos);
                float s = clampf(0.09f * std::sqrt(std::max(dcam, 0.01f)),
                                 gCfg.baseScaleMin, gCfg.baseScaleMax);
                s *= gCfg.baseScaleMul;

                bool anyBranch = false;
                for (const auto& cg : gClusters) { if (cg.layout.isBranch(i)) { anyBranch = true; break; } }
                if(anyBranch){
                    s *= gCfg.branchScaleMul;
                    s = clampf(s, gCfg.branchScaleMin, gCfg.branchScaleMax);
                }

                // Base anchor above node (keep mostly constant in world-space so zoom-out doesn't push labels far away)
                float upBase = 0.85f;
                float pullF  = 0.18f; // toward camera to avoid depth fighting (depth is disabled for text anyway)

                // If focused node: bring label DOWN so it stays on-screen during close zoom
                if (gFocusIdx == i) {
                    upBase = 0.28f;
                    pullF  = 0.22f;
                }

                glm::vec3 anchor = npos + camUp * upBase + fwdCam * pullF;
                // remember where this label is drawn (for leader-lines)
                if((size_t)i < labelAnchor.size()) labelAnchor[(size_t)i] = anchor;

                // Alpha per label
                float aMul = 1.0f;
                if (gFocusIdx >= 0) {
                    aMul = (gFocusIdx == i) ? focusMul : othersMul;
                } else {
                    aMul = othersMul;
                }

                // Node label rendering (bitmap font or line-stroke)
                if (gUseBitmapFont && bmpFont.ready) {
                    bmpFont.appendText(bmpTextVerts, label, anchor, camRight, camUp,
                                       s * 0.9f, tronRGB.r, tronRGB.g, tronRGB.b, 0.92f * aMul);
                } else {
                    glm::vec4 glowCol(tronRGB, 0.18f * aMul);
                    glm::vec4 strokeCol(tronRGB, 0.92f * aMul);
                    appendLabelLines(textGlow,   label, anchor, camRight, camUp, s * 1.06f, glowCol);
                    appendLabelLines(textStroke, label, anchor, camRight, camUp, s,        strokeCol);
                }

                // 3D summary text below the focused node label
                if (gFocusIdx == i && i < (int)nodeEcon.size()) {
                    const auto& meta = nodeEcon[(size_t)i];
                    float summaryScale = s * 0.60f;
                    float summaryUp = upBase - s * 3.5f;

                    // Line 1: value + trend (for econ branches) or summary_3d (for categories)
                    // News branch nodes: label already shows outlet name — skip redundant value line
                    std::string summLine;
                    if (meta.clusterIdx >= 0 && meta.branchIdx >= 0 &&
                        meta.clusterIdx < (int)gClusters.size() && gClusters[(size_t)meta.clusterIdx].liveReload) {
                        // no summary line for news articles — label IS the outlet name
                    } else if (!meta.value.empty()) {
                        summLine = meta.value;
                        if (meta.trend == "up") summLine += " ^";
                        else if (meta.trend == "down") summLine += " V";
                        else if (meta.trend == "stable") summLine += " -";
                    } else if (!meta.summary_3d.empty()) {
                        summLine = meta.summary_3d;
                    }

                    if (!summLine.empty()) {
                        glm::vec3 summAnchor = npos + camUp * summaryUp + fwdCam * pullF;
                        if (gUseBitmapFont && bmpFont.ready) {
                            bmpFont.appendText(bmpTextVerts, summLine, summAnchor, camRight, camUp,
                                               summaryScale * 0.85f, tronRGB.r, tronRGB.g, tronRGB.b, 0.70f * aMul);
                        } else {
                            glm::vec4 summGlow(tronRGB, 0.10f * aMul);
                            glm::vec4 summStroke(tronRGB, 0.70f * aMul);
                            appendLabelLines(textGlow,   summLine, summAnchor, camRight, camUp, summaryScale * 1.06f, summGlow);
                            appendLabelLines(textStroke, summLine, summAnchor, camRight, camUp, summaryScale,         summStroke);
                        }
                    }

                    // Line 2: time horizon
                    if (!meta.time_horizon.empty()) {
                        std::string horizon = meta.time_horizon;
                        for (char& c : horizon) c = (char)std::toupper((unsigned char)c);
                        float line2Up = summaryUp - summaryScale * 3.0f;
                        glm::vec3 line2Anchor = npos + camUp * line2Up + fwdCam * pullF;
                        if (gUseBitmapFont && bmpFont.ready) {
                            bmpFont.appendText(bmpTextVerts, horizon, line2Anchor, camRight, camUp,
                                               summaryScale * 0.7f, tronRGB.r, tronRGB.g, tronRGB.b, 0.55f * aMul);
                        } else {
                            glm::vec4 l2Glow(tronRGB, 0.08f * aMul);
                            glm::vec4 l2Stroke(tronRGB, 0.55f * aMul);
                            appendLabelLines(textGlow,   horizon, line2Anchor, camRight, camUp, summaryScale * 0.8f * 1.06f, l2Glow);
                            appendLabelLines(textStroke, horizon, line2Anchor, camRight, camUp, summaryScale * 0.8f,         l2Stroke);
                        }
                    }
                }
            }
        }

        // Center title for far zoom — per-cluster loop
        if (gMotherBlend > 0.001f) {
            float aMul = gMotherBlend;
            for (size_t ci = 0; ci < gClusters.size(); ++ci) {
                const auto& cg = gClusters[ci];
                if (cg.layout.centerIdx < 0) continue;
                glm::vec3 center = nodes[(size_t)cg.layout.centerIdx].pos;
                glm::vec3 anchor = center + camUp * 0.18f + fwdCam * 0.08f;
                float sBig = cg.polygonRadius * 0.17f;
                const std::string& title = (ci == 0) ? gCfg.groupTitle : cg.title;
                glm::vec3 titleCol = (ci == 0) ? tronRGB : cg.centerColor;

                if (gUseBitmapFont && bmpFont.ready) {
                    bmpFont.appendText(bmpTextVerts, title, anchor, camRight, camUp,
                                       sBig * 0.9f, titleCol.r, titleCol.g, titleCol.b, 0.98f * aMul);
                } else {
                    glm::vec4 glowCol(titleCol, 0.20f * aMul);
                    glm::vec4 strokeCol(titleCol, 0.98f * aMul);
                    appendLabelLines(textGlow,   title, anchor, camRight, camUp, sBig * 1.06f, glowCol);
                    appendLabelLines(textStroke, title, anchor, camRight, camUp, sBig,        strokeCol);
                }
            }
        }

        // --------------------------------------------------
        // Edge labels (only when a node is focused)
        // Show connected node numbers on the lines near their midpoints.
        // --------------------------------------------------
        if(gFocusIdx >= 0 && gMotherBlend < 0.01f){
            int i = gFocusIdx;
            glm::vec3 fpos_i = nodes[i].pos;
            float dcam = glm::length(camPos - fpos_i);
            float sEdge = clampf(0.035f * std::sqrt(std::max(dcam, 0.01f)), 0.045f, 0.10f); // small text
            for(int j : adj[i]){
                // Place the number closer to the focused node (not at the midpoint)
                glm::vec3 fpos_j = nodes[j].pos;
                glm::vec3 ij = (fpos_j - fpos_i);
                float lenIJ = glm::length(ij);
                glm::vec3 dir = (lenIJ > 1e-6f) ? (ij / lenIJ) : camRight;

                // 0.0 = at focused node, 1.0 = at other node
                // Keep it close to the focused node for readability.
                const float tClose = 0.28f; // tweak: smaller = closer to focused node
                glm::vec3 midP = fpos_i + dir * (lenIJ * tClose);

                // Offset slightly off the line and toward the camera to keep it readable
                glm::vec3 side = glm::normalize(glm::cross(dir, fwdCam));
                if(glm::length(side) < 1e-4f) side = camRight;

                // Keep the number tight to the connection and slightly lifted, plus a tiny pull toward camera
                glm::vec3 anchor = midP + side * 0.06f + camUp * 0.04f + fwdCam * 0.08f;

                // Only print the number (1..N) to keep it clean
                std::string label = std::to_string(j + 1);

                // Slightly brighter for edge labels
                glm::vec4 glowCol(tronRGB, 0.14f);
                glm::vec4 strokeCol(tronRGB, 0.88f);

                appendLabelLines(textGlow,   label, anchor, camRight, camUp, sEdge * 1.08f, glowCol);
                appendLabelLines(textStroke, label, anchor, camRight, camUp, sEdge,        strokeCol);
            }
        }

        // Upload label lines (pos+rgba), keeping glow and stroke separate in the buffer
        const GLsizei glowVerts  = (GLsizei)(textGlow.size()   / 7);
        const GLsizei strokeVerts= (GLsizei)(textStroke.size() / 7);

        glBindBuffer(GL_ARRAY_BUFFER, vboT);
        glBufferData(GL_ARRAY_BUFFER,
                     (GLsizeiptr)((textGlow.size() + textStroke.size()) * sizeof(float)),
                     nullptr,
                     GL_DYNAMIC_DRAW);
        if(!textGlow.empty()){
            glBufferSubData(GL_ARRAY_BUFFER, 0,
                            (GLsizeiptr)(textGlow.size() * sizeof(float)),
                            textGlow.data());
        }
        if(!textStroke.empty()){
            glBufferSubData(GL_ARRAY_BUFFER,
                            (GLintptr)(textGlow.size() * sizeof(float)),
                            (GLsizeiptr)(textStroke.size() * sizeof(float)),
                            textStroke.data());
        }
        glBindBuffer(GL_ARRAY_BUFFER, 0);

        // ─── Storm tick: spawn bolts, decay flash ───
        {
            if (nowT >= nextBoltTime) {
                spawnBolt(nowT);
                nextBoltTime = nowT + 3.0 + (double)(rand() % 6000) / 1000.0; // 3-9s
            }
            // Decay flash
            if (lightningFlash > 0.0f) {
                float elapsed = (float)(nowT - flashDecayStart);
                lightningFlash *= std::max(0.0f, 1.0f - elapsed * 8.0f); // fast decay
                if (lightningFlash < 0.001f) lightningFlash = 0.0f;
            }
            // Remove expired bolts
            for (auto it = activeBolts.begin(); it != activeBolts.end(); ) {
                if (nowT - it->birthTime > it->lifetime) it = activeBolts.erase(it);
                else ++it;
            }
        }

        // --- Grid Floor & Particles (only render when scene is visible) ---
        if (sceneFade > 0.01f) {
        // --- Grid Floor (Outlands neon grid, additive glow) ---
        glDepthMask(GL_FALSE);
        glBlendFunc(GL_SRC_ALPHA, GL_ONE);
        glUseProgram(progGrid);
        glUniformMatrix4fv(glGetUniformLocation(progGrid, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glUniform3fv(glGetUniformLocation(progGrid, "uCamPos"), 1, glm::value_ptr(camPos));
        glUniform1f(glGetUniformLocation(progGrid, "uTime"), (float)nowT);
        glUniform1f(glGetUniformLocation(progGrid, "uLightningFlash"), lightningFlash);
        // Height fog uniforms
        glUniform1f(glGetUniformLocation(progGrid, "uFogFloor"), fogFloor);
        glUniform1f(glGetUniformLocation(progGrid, "uHeightFogDensity"), heightFogDensity);
        glUniform1f(glGetUniformLocation(progGrid, "uHeightFogStrength"), heightFogStrength);
        // City direction (normalized)
        glm::vec3 cityDir = glm::normalize(glm::vec3(1.0f, 0.0f, 0.0f)); // +X direction
        glUniform3fv(glGetUniformLocation(progGrid, "uCityDir"), 1, glm::value_ptr(cityDir));
        // Pass cluster centers for proximity glow
        {
            int cc = std::min((int)gClusters.size(), 8);
            glUniform1i(glGetUniformLocation(progGrid, "uClusterCount"), cc);
            for (int i = 0; i < cc; i++) {
                std::string name = "uClusterCenters[" + std::to_string(i) + "]";
                glUniform3fv(glGetUniformLocation(progGrid, name.c_str()), 1,
                             glm::value_ptr(gClusters[(size_t)i].offset));
            }
        }
        glBindVertexArray(vaoGrid);
        glDrawArrays(GL_TRIANGLES, 0, 6);
        glBindVertexArray(0);

        // --- Lightning bolts rendering ---
        if (!activeBolts.empty()) {
            std::vector<float> boltVerts;
            boltVerts.reserve(activeBolts.size() * 14 * 7);
            for (const auto& bolt : activeBolts) {
                float age = (float)(nowT - bolt.birthTime);
                float fade = 1.0f - (age / bolt.lifetime);
                fade = fade * fade; // quadratic falloff
                for (size_t s = 0; s + 1 < bolt.points.size(); s++) {
                    const auto& a = bolt.points[s];
                    const auto& b = bolt.points[s + 1];
                    boltVerts.insert(boltVerts.end(), {
                        a.x, a.y, a.z, bolt.color.r, bolt.color.g, bolt.color.b, bolt.color.a * fade,
                        b.x, b.y, b.z, bolt.color.r, bolt.color.g, bolt.color.b, bolt.color.a * fade * 0.7f
                    });
                }
            }
            if (!boltVerts.empty()) {
                glUseProgram(progBolt);
                glUniformMatrix4fv(glGetUniformLocation(progBolt, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
                glBindVertexArray(vaoBolt);
                glBindBuffer(GL_ARRAY_BUFFER, vboBolt);
                glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(boltVerts.size() * sizeof(float)),
                             boltVerts.data(), GL_DYNAMIC_DRAW);
                glLineWidth(2.0f);
                glDrawArrays(GL_LINES, 0, (GLsizei)(boltVerts.size() / 7));
                glBindVertexArray(0);
            }
        }

        // --- Distant City Silhouette (+X horizon, far away, subtle glow) ---
        {
            // Alpha: always at least faintly visible, stronger on far zoom
            float cityAlpha = sceneFade * clampf((gDist - 5.0f) / 10.0f, 0.12f, 1.0f);
            cityAlpha *= (1.0f + gMotherBlend * 0.6f);

            std::vector<float> cityVerts;
            cityVerts.reserve(6000);
            float gridY = -12.0f;
            // City is VERY far away — near the clip plane horizon
            float beamX = 320.0f, beamZ = 0.0f;

            // ── Central Energy Beam (the city's main tower — far and tall) ──
            float beamH = 160.0f;
            float beamPulse = 0.65f + 0.35f * sinf((float)nowT * 1.2f);
            float beamA = cityAlpha * 0.55f * beamPulse;
            // Main beam (bright, visible from far)
            cityVerts.insert(cityVerts.end(), {
                beamX, gridY, beamZ,            0.0f, 0.9f, 1.0f, beamA,
                beamX, gridY + beamH, beamZ,    0.15f, 0.75f, 0.95f, beamA * 0.2f
            });
            // Wide glow flanks (thicker to remain visible at distance)
            for (float side : {-5.0f, 5.0f, -10.0f, 10.0f}) {
                float flankA = beamA * (0.35f - std::abs(side) * 0.02f);
                float flankH = beamH * (0.7f - std::abs(side) * 0.025f);
                cityVerts.insert(cityVerts.end(), {
                    beamX, gridY, beamZ + side,         0.0f, 0.7f, 0.9f, flankA,
                    beamX, gridY + flankH, beamZ + side, 0.0f, 0.5f, 0.8f, flankA * 0.06f
                });
            }
            // Secondary spires (several tall towers around the main one)
            for (auto [dx, dz, hm] : std::vector<std::tuple<float,float,float>>{
                {18.0f, 12.0f, 0.55f}, {-12.0f, -15.0f, 0.45f}, {28.0f, -8.0f, 0.40f},
                {-22.0f, 18.0f, 0.35f}, {35.0f, 5.0f, 0.30f}, {-30.0f, -5.0f, 0.25f}}) {
                float sa = beamA * 0.35f;
                cityVerts.insert(cityVerts.end(), {
                    beamX+dx, gridY, beamZ+dz,                      0.0f, 0.6f, 0.85f, sa,
                    beamX+dx, gridY + beamH * hm, beamZ+dz,        0.0f, 0.45f, 0.7f, sa * 0.08f
                });
            }

            // ── Wide horizon glow band (the key "city lights beyond horizon" effect) ──
            // Multiple broad horizontal bands that span across the entire city direction
            // These create the diffused light-pollution glow sitting on the horizon
            for (int band = 0; band < 12; band++) {
                float by = gridY + (float)band * 1.5f;
                float bandFade = expf(-(float)band * 0.15f);  // exponential fade upward
                float hrzA = cityAlpha * 0.10f * bandFade;
                float spanZ = 100.0f + (float)band * 10.0f;
                float nearX = 140.0f;
                float farX = 400.0f;
                // Left edge
                cityVerts.insert(cityVerts.end(), {
                    nearX, by, -spanZ,    0.0f, 0.45f, 0.65f, hrzA * 0.3f,
                    farX, by, -spanZ * 0.3f,  0.0f, 0.55f, 0.75f, hrzA
                });
                // Right edge
                cityVerts.insert(cityVerts.end(), {
                    nearX, by, spanZ,     0.0f, 0.45f, 0.65f, hrzA * 0.3f,
                    farX, by, spanZ * 0.3f,   0.0f, 0.55f, 0.75f, hrzA
                });
                // Center (brightest)
                cityVerts.insert(cityVerts.end(), {
                    nearX, by, -spanZ * 0.2f,  0.0f, 0.5f, 0.7f, hrzA * 0.6f,
                    farX, by, spanZ * 0.2f,    0.0f, 0.6f, 0.8f, hrzA
                });
            }

            // ══════════════════════════════════════════════════════════════
            // ── OUTLANDS: Reference + Ignition Box system ──
            // Grid-based. 150 reference boxes → cross propagation → Q_k regions
            // → 4 sub-spaces per Q_k with independent noise fields.
            // Pre-computed once, vertices generated per frame.
            // ══════════════════════════════════════════════════════════════

            // --- Pre-computation (runs once) ---
            struct OutCell { float h, rot, sx, sz, cv; };
            static std::vector<OutCell> gOutCells;
            static const float OC = 10.0f; // cellSize
            static const float OMX = -200.0f, OXX = 800.0f;
            static const float OMZ = -700.0f, OXZ = 700.0f;
            static const int ONX = (int)((OXX - OMX) / OC);  // 100
            static const int ONZ = (int)((OXZ - OMZ) / OC);  // 140
            static std::vector<bool> gOutIsCross;
            static std::vector<bool> gOutIsRef;

            if (!gOutReady) {
                int total = ONX * ONZ;
                gOutCells.resize((size_t)total);

                // Pseudo-random (integer hash — uncorrelated for sequential seeds)
                auto pr = [](int s) -> float {
                    unsigned int x = (unsigned int)s;
                    x = ((x >> 16) ^ x) * 0x45d9f3bu;
                    x = ((x >> 16) ^ x) * 0x45d9f3bu;
                    x = (x >> 16) ^ x;
                    return (float)(x & 0x7FFF) / 32767.0f;
                };
                // Value noise 2D
                auto vn = [&pr](float x, float z, int sd) -> float {
                    int ix = (int)floorf(x), iz = (int)floorf(z);
                    float fx = x-(float)ix, fz = z-(float)iz;
                    fx = fx*fx*(3.0f-2.0f*fx); fz = fz*fz*(3.0f-2.0f*fz);
                    float n00=pr(ix*374761+iz*668265+sd), n10=pr((ix+1)*374761+iz*668265+sd);
                    float n01=pr(ix*374761+(iz+1)*668265+sd), n11=pr((ix+1)*374761+(iz+1)*668265+sd);
                    return (n00*(1-fx)+n10*fx)*(1-fz)+(n01*(1-fx)+n11*fx)*fz;
                };
                // FBM noise
                auto fbm = [&vn](float x, float z, int sd, int oct, float sc) -> float {
                    float v=0,a=1,f=sc,ta=0;
                    for(int o=0;o<oct;o++){v+=vn(x*f,z*f,sd+o*100)*a;ta+=a;f*=2;a*=0.5f;}
                    return v/ta;
                };

                // Grid ownership
                std::vector<int> own(total, -1);
                std::vector<int> sSp(total, 0);

                // === Phase 1: Place 150 reference boxes ===
                const int NR = 150;
                struct Ref { int gi,gj; float h,rot,sx,sz; int eU,eD,eL,eR; };
                std::vector<Ref> refs(NR);
                int MS = 42;
                for (int k=0; k<NR; k++) {
                    int gi,gj,idx; // ensure unique positions
                    do {
                        gi = 1+(int)(pr(MS+k*7+1)*(ONX-2));
                        gj = 1+(int)(pr(MS+k*7+2)*(ONZ-2));
                        idx = gi*ONZ+gj; MS += (own[idx]!=-1)?3:0;
                    } while (own[idx]!=-1);
                    refs[k]={gi,gj,
                        0.3f+pr(MS+k*7+3)*2.2f,       // height
                        pr(MS+k*7+4)*3.14159f,         // rotation
                        OC*(0.7f+pr(MS+k*7+5)*0.6f),   // sizeX
                        OC*(0.7f+pr(MS+k*7+6)*0.6f),   // sizeZ
                        0,0,0,0};
                    own[idx]=k;
                }

                // === Phase 2: Simultaneous cross propagation ===
                std::vector<bool> aU(NR,true),aD(NR,true),aL(NR,true),aR(NR,true);
                gOutIsCross.assign(total, false);
                gOutIsRef.assign(total, false);
                for(int k=0;k<NR;k++){
                    int ri=refs[k].gi*ONZ+refs[k].gj;
                    gOutIsCross[ri]=true;
                    gOutIsRef[ri]=true;
                }
                bool any=true;
                while(any){
                    any=false;
                    for(int k=0;k<NR;k++){
                        int ri=refs[k].gi, rj=refs[k].gj;
                        if(aU[k]){int nj=rj+refs[k].eU+1;
                            if(nj<ONZ){int id2=ri*ONZ+nj;
                                if(own[id2]==-1){own[id2]=k;gOutIsCross[id2]=true;refs[k].eU++;any=true;}
                                else aU[k]=false;
                            }else aU[k]=false;}
                        if(aD[k]){int nj=rj-refs[k].eD-1;
                            if(nj>=0){int id2=ri*ONZ+nj;
                                if(own[id2]==-1){own[id2]=k;gOutIsCross[id2]=true;refs[k].eD++;any=true;}
                                else aD[k]=false;
                            }else aD[k]=false;}
                        if(aR[k]){int ni=ri+refs[k].eR+1;
                            if(ni<ONX){int id2=ni*ONZ+rj;
                                if(own[id2]==-1){own[id2]=k;gOutIsCross[id2]=true;refs[k].eR++;any=true;}
                                else aR[k]=false;
                            }else aR[k]=false;}
                        if(aL[k]){int ni=ri-refs[k].eL-1;
                            if(ni>=0){int id2=ni*ONZ+rj;
                                if(own[id2]==-1){own[id2]=k;gOutIsCross[id2]=true;refs[k].eL++;any=true;}
                                else aL[k]=false;
                            }else aL[k]=false;}
                    }
                }

                // === Phase 3: Fill Q_k interiors, assign sub-spaces ===
                for(int k=0;k<NR;k++){
                    int ri=refs[k].gi,rj=refs[k].gj;
                    int iMn=ri-refs[k].eL, iMx=ri+refs[k].eR;
                    int jMn=rj-refs[k].eD, jMx=rj+refs[k].eU;
                    for(int i=std::max(0,iMn);i<=std::min(ONX-1,iMx);i++){
                        for(int j=std::max(0,jMn);j<=std::min(ONZ-1,jMx);j++){
                            int id2=i*ONZ+j;
                            if(own[id2]!=-1 && own[id2]!=k) continue;
                            own[id2]=k;
                            bool rt=i>ri, up=j>rj;
                            sSp[id2]= rt?(up?0:1):(up?3:2);
                        }
                    }
                }
                // BFS fill remaining unowned cells
                std::vector<int> bfs;
                bfs.reserve(total);
                for(int i=0;i<total;i++) if(own[i]!=-1) bfs.push_back(i);
                for(size_t qi=0;qi<bfs.size();qi++){
                    int id2=bfs[qi], ci=id2/ONZ, cj=id2%ONZ;
                    int dirs[4][2]={{1,0},{-1,0},{0,1},{0,-1}};
                    for(auto&d:dirs){
                        int ni=ci+d[0],nj=cj+d[1];
                        if(ni<0||ni>=ONX||nj<0||nj>=ONZ) continue;
                        int nid=ni*ONZ+nj;
                        if(own[nid]!=-1) continue;
                        own[nid]=own[id2]; sSp[nid]=sSp[id2];
                        bfs.push_back(nid);
                    }
                }

                // === Phase 4: Sub-space noise params ===
                struct SP { float hSc,hAmp,dSc,lenV; int oct,off; };
                SP sp[4]={
                    {0.15f,1.8f,0.08f,0.30f, 3,   0},
                    {0.22f,1.2f,0.12f,0.40f, 2,1000},
                    {0.10f,2.0f,0.06f,0.25f, 4,2000},
                    {0.18f,1.5f,0.10f,0.35f, 3,3000},
                };

                // === Phase 5: Calculate cell properties ===
                for(int id2=0; id2<total; id2++){
                    int ci=id2/ONZ, cj=id2%ONZ;
                    int k=own[id2], s=sSp[id2];
                    auto&P=sp[s]; auto&R=refs[k];
                    float wx=OMX+ci*OC, wz=OMZ+cj*OC;

                    // Distance to reference → influence weight
                    float dx=(float)(ci-R.gi)*OC, dz=(float)(cj-R.gj)*OC;
                    float d=sqrtf(dx*dx+dz*dz);
                    float qHalf=std::max((float)(R.eL+R.eR),(float)(R.eU+R.eD))*OC*0.5f;
                    if(qHalf<OC) qHalf=OC*5.0f;
                    float w=expf(-d/qHalf);

                    // Noise sampling
                    float nH=fbm(wx,wz,MS+P.off,P.oct,P.hSc);
                    float nR=fbm(wx,wz,MS+P.off+500,P.oct,P.dSc);
                    float nL=fbm(wx,wz,MS+P.off+700,P.oct,P.hSc*1.5f);

                    // Error (small gaussian-ish via central limit)
                    float curErr=gOutErr[s];
                    float eH=(pr(id2*31+1)-0.5f)*2.0f*curErr;
                    float eR2=(pr(id2*37+2)-0.5f)*0.07f; // ±2°
                    float eL2=(pr(id2*41+3)-0.5f)*2.0f*curErr;

                    // Final properties: ref*w + noise*(1-w) + error
                    auto&C=gOutCells[id2];
                    C.h = R.h*w + (0.2f+nH*P.hAmp)*(1-w) + eH;
                    C.h = std::max(0.05f, C.h);
                    C.rot = R.rot*w + (nR*3.14159f)*(1-w) + eR2;
                    float bSz=(R.sx+R.sz)*0.5f;
                    C.sx = bSz*w + OC*(0.7f+nL*P.lenV)*(1-w) + eL2*OC;
                    C.sz = bSz*w + OC*(0.7f+(1-nL)*P.lenV)*(1-w) + eL2*OC;
                    C.sx = std::max(OC*0.5f, std::min(OC*1.3f, C.sx));
                    C.sz = std::max(OC*0.5f, std::min(OC*1.3f, C.sz));
                    C.cv = 0.008f + pr(id2*19+3)*0.012f;
                }

                // === Phase 6: Neighbor smoothing pass ===
                std::vector<OutCell> sm = gOutCells;
                for(int i=1;i<ONX-1;i++){
                    for(int j=1;j<ONZ-1;j++){
                        int id2=i*ONZ+j;
                        auto&c=gOutCells[id2];
                        auto&u=gOutCells[(i-1)*ONZ+j],&d2=gOutCells[(i+1)*ONZ+j];
                        auto&l=gOutCells[i*ONZ+j-1],&r=gOutCells[i*ONZ+j+1];
                        float aH=(u.h+d2.h+l.h+r.h)*0.25f;
                        float aR2=(u.rot+d2.rot+l.rot+r.rot)*0.25f;
                        sm[id2].h = c.h*0.7f + aH*0.3f;
                        sm[id2].rot = c.rot*0.7f + aR2*0.3f;
                    }
                }
                gOutCells = sm;

                gOutReady = true;
                std::cout << "[Outlands] Generated " << total << " cells ("
                          << ONX << "x" << ONZ << "), " << NR << " refs\n";
            }

            // --- Per-frame vertex generation ---
            auto pseudoRand = [](int seed) -> float {
                return (float)((seed * 1103515245 + 12345) & 0x7FFF) / 32767.0f;
            };

            std::vector<float> cityFillVerts;
            cityFillVerts.reserve((size_t)(ONX * ONZ) * 12 * 7);

            for(int i=0; i<ONX; i++){
                for(int j=0; j<ONZ; j++){
                    int idx = i*ONZ+j;
                    auto&C = gOutCells[idx];
                    float wx = OMX + i*OC, wz = OMZ + j*OC;

                    float hw=C.sx*0.5f, hd=C.sz*0.5f;
                    float cR=cosf(C.rot), sR=sinf(C.rot);
                    float yB=gridY, yT=gridY+C.h;

                    // 4 rotated corners
                    float x0=wx+(-hw*cR+hd*sR), z0=wz+(-hw*sR-hd*cR);
                    float x1=wx+(hw*cR+hd*sR),  z1=wz+(hw*sR-hd*cR);
                    float x2=wx+(hw*cR-hd*sR),  z2=wz+(hw*sR+hd*cR);
                    float x3=wx+(-hw*cR-hd*sR), z3=wz+(-hw*sR+hd*cR);

                    float fr=C.cv*0.4f, fg=C.cv, fb=C.cv*1.6f;
                    // Debug color override: ref=white, cross=orange
                    if(gBlockDebugColor && !gOutIsCross.empty()){
                        if(gOutIsRef[idx]){ fr=1.0f; fg=1.0f; fb=1.0f; }
                        else if(gOutIsCross[idx]){ fr=1.0f; fg=0.5f; fb=0.0f; }
                    }
                    float fillA=cityAlpha*0.95f;

                    // TOP FACE
                    cityFillVerts.insert(cityFillVerts.end(),{
                        x0,yT,z0,fr,fg,fb,fillA, x1,yT,z1,fr,fg,fb,fillA, x2,yT,z2,fr,fg,fb,fillA});
                    cityFillVerts.insert(cityFillVerts.end(),{
                        x0,yT,z0,fr,fg,fb,fillA, x2,yT,z2,fr,fg,fb,fillA, x3,yT,z3,fr,fg,fb,fillA});

                    // WALLS (skip far cells for perf: top-only beyond 350)
                    float dCam=sqrtf(wx*wx+wz*wz);
                    if(dCam < 400.0f){
                        float wF=fr*0.6f,wG=fg*0.6f,wB=fb*0.6f,wA=fillA,wT=fillA*0.8f;
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x0,yB,z0,wF,wG,wB,wA, x1,yB,z1,wF,wG,wB,wA, x1,yT,z1,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x0,yB,z0,wF,wG,wB,wA, x1,yT,z1,wF,wG,wB,wT, x0,yT,z0,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x1,yB,z1,wF,wG,wB,wA, x2,yB,z2,wF,wG,wB,wA, x2,yT,z2,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x1,yB,z1,wF,wG,wB,wA, x2,yT,z2,wF,wG,wB,wT, x1,yT,z1,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x2,yB,z2,wF,wG,wB,wA, x3,yB,z3,wF,wG,wB,wA, x3,yT,z3,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x2,yB,z2,wF,wG,wB,wA, x3,yT,z3,wF,wG,wB,wT, x2,yT,z2,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x3,yB,z3,wF,wG,wB,wA, x0,yB,z0,wF,wG,wB,wA, x0,yT,z0,wF,wG,wB,wT});
                        cityFillVerts.insert(cityFillVerts.end(),{
                            x3,yB,z3,wF,wG,wB,wA, x0,yT,z0,wF,wG,wB,wT, x3,yT,z3,wF,wG,wB,wT});
                    }

                    // Edge glow (sparse ~8%)
                    if(pseudoRand(idx*41+9) > 0.92f){
                        float ba=cityAlpha*0.08f*pseudoRand(idx*17+5);
                        float edgeA=ba*0.7f;
                        cityVerts.insert(cityVerts.end(),{
                            x0,yT,z0, 0.0f,0.55f,0.75f,edgeA,
                            x1,yT,z1, 0.0f,0.55f,0.75f,edgeA});
                        cityVerts.insert(cityVerts.end(),{
                            x1,yT,z1, 0.0f,0.4f,0.6f,edgeA*0.5f,
                            x1,yB,z1, 0.0f,0.6f,0.8f,edgeA*0.2f});
                    }
                }
            }

            // ── Concentric rings at beam base (spinning) ──
            for (int ring = 0; ring < 4; ring++) {
                float r = 20.0f + (float)ring * 15.0f;
                float ringA = cityAlpha * 0.12f / (1.0f + (float)ring * 0.35f);
                float ringSpeed = 0.18f + (float)ring * 0.08f;
                int segs = 40;
                for (int s = 0; s < segs; s++) {
                    float a1 = (float)s / (float)segs * 6.2832f + (float)nowT * ringSpeed;
                    float a2 = (float)(s + 1) / (float)segs * 6.2832f + (float)nowT * ringSpeed;
                    cityVerts.insert(cityVerts.end(), {
                        beamX + cosf(a1)*r, gridY + 0.05f, beamZ + sinf(a1)*r,
                        0.0f, 0.8f, 1.0f, ringA,
                        beamX + cosf(a2)*r, gridY + 0.05f, beamZ + sinf(a2)*r,
                        0.0f, 0.8f, 1.0f, ringA
                    });
                }
            }

            // Pass 1: Solid building fills (regular blending — opaque dark silhouettes)
            if (!cityFillVerts.empty()) {
                glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
                glUseProgram(progBolt);
                glUniformMatrix4fv(glGetUniformLocation(progBolt, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
                glBindVertexArray(vaoBolt);
                glBindBuffer(GL_ARRAY_BUFFER, vboBolt);
                glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(cityFillVerts.size() * sizeof(float)),
                             cityFillVerts.data(), GL_DYNAMIC_DRAW);
                glDrawArrays(GL_TRIANGLES, 0, (GLsizei)(cityFillVerts.size() / 7));
                glBindVertexArray(0);
            }
            // Pass 2: Glowing edge lines, windows, beams, rings (additive on top)
            if (!cityVerts.empty()) {
                glBlendFunc(GL_SRC_ALPHA, GL_ONE);
                glUseProgram(progBolt);
                glUniformMatrix4fv(glGetUniformLocation(progBolt, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
                glBindVertexArray(vaoBolt);
                glBindBuffer(GL_ARRAY_BUFFER, vboBolt);
                glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(cityVerts.size() * sizeof(float)),
                             cityVerts.data(), GL_DYNAMIC_DRAW);
                glLineWidth(1.5f);
                glDrawArrays(GL_LINES, 0, (GLsizei)(cityVerts.size() / 7));
                glBindVertexArray(0);
            }
        }

        glDepthMask(GL_TRUE);
        glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);

        // --- Background Particles (update + render) ---
        {
            std::vector<float> partVerts((size_t)PARTICLE_COUNT * 7);
            for (int i = 0; i < PARTICLE_COUNT; i++) {
                auto& p = particles[(size_t)i];
                p.pos += p.vel * dt;
                if (glm::length(p.pos) > 60.0f) {
                    float theta = frand(0.0f, 6.2832f);
                    float phi   = frand(-1.0f, 1.0f);
                    float r     = frand(5.0f, 55.0f);
                    float cp    = std::sqrt(1.0f - phi * phi);
                    p.pos = glm::vec3(std::cos(theta) * cp * r, frand(-3.0f, 8.0f), std::sin(theta) * cp * r);
                    float spd = frand(0.01f, 0.04f);
                    p.vel = glm::normalize(glm::vec3(frand(-1,1), frand(-1,1), frand(-1,1))) * spd;
                    p.alpha = frand(0.06f, 0.16f);
                    p.col = glm::vec3(0.0f, 0.7f + frand(-0.1f, 0.1f), 0.85f + frand(-0.1f, 0.1f));
                }
                size_t base = (size_t)i * 7;
                partVerts[base + 0] = p.pos.x;
                partVerts[base + 1] = p.pos.y;
                partVerts[base + 2] = p.pos.z;
                partVerts[base + 3] = p.col.r;
                partVerts[base + 4] = p.col.g;
                partVerts[base + 5] = p.col.b;
                partVerts[base + 6] = p.alpha * sceneFade;
            }
            glBindBuffer(GL_ARRAY_BUFFER, vboParticle);
            glBufferSubData(GL_ARRAY_BUFFER, 0, (GLsizeiptr)(partVerts.size() * sizeof(float)), partVerts.data());
            glBindBuffer(GL_ARRAY_BUFFER, 0);

            glDepthMask(GL_FALSE);
            glBlendFunc(GL_SRC_ALPHA, GL_ONE);
            glUseProgram(progPoints);
            glUniformMatrix4fv(glGetUniformLocation(progPoints, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
            glUniform3fv(glGetUniformLocation(progPoints, "uCamPos"), 1, glm::value_ptr(camPos));
            glUniform1f(glGetUniformLocation(progPoints, "uFogDensity"), distFogPoints);
            glUniform1f(glGetUniformLocation(progPoints, "uFogFloor"), fogFloor);
            glUniform1f(glGetUniformLocation(progPoints, "uHeightFogDensity"), heightFogDensity);
            glUniform1f(glGetUniformLocation(progPoints, "uHeightFogStrength"), heightFogStrength);
            glBindVertexArray(vaoParticle);
            glDrawArrays(GL_POINTS, 0, PARTICLE_COUNT);
            glBindVertexArray(0);
            glDepthMask(GL_TRUE);
            glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        }
        } // end sceneFade > 0.01

        // Lines (kVS shared with progPoints — disable wave for lines)
        glUseProgram(progLines);
        glUniformMatrix4fv(glGetUniformLocation(progLines, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glUniform3fv(glGetUniformLocation(progLines, "uCamPos"), 1, glm::value_ptr(camPos));
        glUniform1f(glGetUniformLocation(progLines, "uFogDensity"), distFogLines);
        glUniform1f(glGetUniformLocation(progLines, "uFogFloor"), fogFloor);
        glUniform1f(glGetUniformLocation(progLines, "uHeightFogDensity"), heightFogDensity);
        glUniform1f(glGetUniformLocation(progLines, "uHeightFogStrength"), heightFogStrength);
        glUniform1f(glGetUniformLocation(progLines, "uWaveT"), -1.0f); // wave OFF for lines
        glBindVertexArray(vaoL);
        glLineWidth(1.0f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(lineDyn.size() / 7));

        // Turningpoint leader-lines: thin, semi-transparent TRON-blue lines between the label text and its node.
        // (This is what indicates a Turningpoint label is associated with its node; it does NOT change node/edge colors.)
        {
            // Only show these when node labels are visible (not in far-zoom NodeGroup title mode)
            const float nodeLabelMulLocal = (1.0f - gMotherBlend) * sceneFade;
            if(nodeLabelMulLocal > 0.001f){
                std::vector<float> tp;
                int totalBase = 0;
                for (const auto& cg : gClusters) totalBase += cg.layout.baseN;
                tp.reserve((size_t)std::max(0, (int)nodes.size() - totalBase) * 2u * 7u);

                const glm::vec3 tronRGB(187.0f/255.0f, 230.0f/255.0f, 246.0f/255.0f);
                const float a = gCfg.highlightAlpha;

                // 하이라이터 줄: 노드를 클릭(포커스)했을 때, 그 노드에 대해서만 표시
                if(gCfg.highlightEnabled && gFocusIdx >= 0){
                    const int bi = gFocusIdx;
                    if((size_t)bi < labelAnchor.size()){
                        glm::vec3 A = nodes[bi].pos + fwdCam * gCfg.startFwdOffset;

                        glm::vec3 B = labelAnchor[(size_t)bi] - camUp * gCfg.endUpOffset + fwdCam * gCfg.endFwdOffset;

                        tp.insert(tp.end(), {
                            A.x, A.y, A.z, tronRGB.r, tronRGB.g, tronRGB.b, a,
                            B.x, B.y, B.z, tronRGB.r, tronRGB.g, tronRGB.b, a
                        });
                    }
                }

                if(!tp.empty()){
                    glBindBuffer(GL_ARRAY_BUFFER, vboFL);
                    glBufferData(GL_ARRAY_BUFFER, (GLsizeiptr)(tp.size() * sizeof(float)), tp.data(), GL_DYNAMIC_DRAW);
                    glBindBuffer(GL_ARRAY_BUFFER, 0);

                    // Draw as an overlay (no depth) so the leader-lines don't flicker or get hidden.
                    glUseProgram(progLines);
                    glUniformMatrix4fv(glGetUniformLocation(progLines, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));

                    glDisable(GL_DEPTH_TEST);
                    glDepthMask(GL_FALSE);

                    glBindVertexArray(vaoFL);
                    glLineWidth(1.0f);
                    glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
                    glDrawArrays(GL_LINES, 0, (GLsizei)(tp.size() / 7));
                    glBindVertexArray(0);

                    glDepthMask(GL_TRUE);
                    glEnable(GL_DEPTH_TEST);
                }
            }
        }

        // Label text (neon stroke/glow)
        glUseProgram(progLines);
        glUniformMatrix4fv(glGetUniformLocation(progLines, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));

        // Draw text without depth to prevent flicker / z-fighting
        glDisable(GL_DEPTH_TEST);
        glDepthMask(GL_FALSE);

        glBindVertexArray(vaoT);

        // Glow (additive)
        glBlendFunc(GL_SRC_ALPHA, GL_ONE);
        glLineWidth(4.0f);
        glDrawArrays(GL_LINES, 0, glowVerts);

        // Stroke (normal alpha blend)
        glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
        glLineWidth(2.0f);
        glDrawArrays(GL_LINES, glowVerts, strokeVerts);

        // ─── Bitmap Font Text Rendering ───
        // Flush dynamically baked glyphs (Korean etc.) to GPU before drawing
        if (gUseBitmapFont && bmpFont.ready) bmpFont.flushAtlas();
        if (gUseBitmapFont && bmpFont.ready && !bmpTextVerts.empty()) {
            glBlendFunc(GL_SRC_ALPHA, GL_ONE_MINUS_SRC_ALPHA);
            glUseProgram(bmpFont.progText);
            glUniformMatrix4fv(glGetUniformLocation(bmpFont.progText, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));

            glActiveTexture(GL_TEXTURE0);
            glBindTexture(GL_TEXTURE_2D, bmpFont.texAtlas);
            glUniform1i(glGetUniformLocation(bmpFont.progText, "uAtlas"), 0);

            glBindVertexArray(vaoBmpText);
            glBindBuffer(GL_ARRAY_BUFFER, vboBmpText);
            glBufferData(GL_ARRAY_BUFFER,
                         (GLsizeiptr)(bmpTextVerts.size() * sizeof(float)),
                         bmpTextVerts.data(), GL_DYNAMIC_DRAW);
            glDrawArrays(GL_TRIANGLES, 0, (GLsizei)(bmpTextVerts.size() / 9));

            glBindTexture(GL_TEXTURE_2D, 0);
            glBindVertexArray(0);
        }

        glDepthMask(GL_TRUE);
        glEnable(GL_DEPTH_TEST);

        // Points
        glUseProgram(progPoints);
        glUniformMatrix4fv(glGetUniformLocation(progPoints, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glUniform3fv(glGetUniformLocation(progPoints, "uCamPos"), 1, glm::value_ptr(camPos));
        glUniform1f(glGetUniformLocation(progPoints, "uFogDensity"), distFogPoints);
        glUniform1f(glGetUniformLocation(progPoints, "uFogFloor"), fogFloor);
        glUniform1f(glGetUniformLocation(progPoints, "uHeightFogDensity"), heightFogDensity);
        glUniform1f(glGetUniformLocation(progPoints, "uHeightFogStrength"), heightFogStrength);
        // Wave animation uniforms
        // Select active wave from most-recently-triggered cluster
        {
            float activeWaveT = -1.0f;
            glm::vec3 activeWaveOrig(0.0f);
            getActiveWave(activeWaveT, activeWaveOrig);
            glUniform1f(glGetUniformLocation(progPoints, "uWaveT"),     activeWaveT);
            glUniform3fv(glGetUniformLocation(progPoints, "uWaveOrig"), 1, glm::value_ptr(activeWaveOrig));
        }
        glUniform1f(glGetUniformLocation(progPoints, "uWaveSpeed"), 4.0f);
        glBindVertexArray(vaoP);
        glDrawArrays(GL_POINTS, 0, (GLsizei)nodes.size());

        glBindVertexArray(0);

        // ════════════ END SCENE RENDER → POST-PROCESSING ════════════
        // At this point, full scene is in hdrFBO.colorTex (GL_RGBA16F)

        glDisable(GL_DEPTH_TEST);
        glDepthMask(GL_FALSE);
        glDisable(GL_BLEND);  // post-processing is fullscreen overwrite, no blending

        // ── Pass 1: Bright-Pass extraction → bloomFBO[0] (half-res) ──
        glBindFramebuffer(GL_FRAMEBUFFER, bloomFBO[0].fbo);
        glViewport(0, 0, bloomFBO[0].w, bloomFBO[0].h);
        glClear(GL_COLOR_BUFFER_BIT);
        glUseProgram(progBrightPass);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, hdrFBO.colorTex);
        glUniform1i(glGetUniformLocation(progBrightPass, "uHDR"), 0);
        glUniform1f(glGetUniformLocation(progBrightPass, "uThreshold"), bloomThreshold);
        glBindVertexArray(vaoSkyQuad);  // reuse fullscreen quad
        glDrawArrays(GL_TRIANGLES, 0, 6);

        // ── Pass 2: Gaussian blur ping-pong ──
        glUseProgram(progBlur);
        glUniform1i(glGetUniformLocation(progBlur, "uTex"), 0);
        for (int iter = 0; iter < bloomIterations; iter++) {
            // Horizontal: bloomFBO[0] → bloomFBO[1]
            glBindFramebuffer(GL_FRAMEBUFFER, bloomFBO[1].fbo);
            glViewport(0, 0, bloomFBO[1].w, bloomFBO[1].h);
            glClear(GL_COLOR_BUFFER_BIT);
            glBindTexture(GL_TEXTURE_2D, bloomFBO[0].colorTex);
            glUniform2f(glGetUniformLocation(progBlur, "uDirection"), 1.0f, 0.0f);
            glDrawArrays(GL_TRIANGLES, 0, 6);

            // Vertical: bloomFBO[1] → bloomFBO[0]
            glBindFramebuffer(GL_FRAMEBUFFER, bloomFBO[0].fbo);
            glViewport(0, 0, bloomFBO[0].w, bloomFBO[0].h);
            glClear(GL_COLOR_BUFFER_BIT);
            glBindTexture(GL_TEXTURE_2D, bloomFBO[1].colorTex);
            glUniform2f(glGetUniformLocation(progBlur, "uDirection"), 0.0f, 1.0f);
            glDrawArrays(GL_TRIANGLES, 0, 6);
        }

        // ── Pass 3: Composite (scene + bloom) + Tone Map + Gamma → fxaaFBO ──
        glBindFramebuffer(GL_FRAMEBUFFER, fxaaFBO.fbo);
        glViewport(0, 0, gW, gH);
        glClear(GL_COLOR_BUFFER_BIT);
        glUseProgram(progComposite);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, hdrFBO.colorTex);
        glUniform1i(glGetUniformLocation(progComposite, "uScene"), 0);
        glActiveTexture(GL_TEXTURE1);
        glBindTexture(GL_TEXTURE_2D, bloomFBO[0].colorTex);
        glUniform1i(glGetUniformLocation(progComposite, "uBloom"), 1);
        glUniform1f(glGetUniformLocation(progComposite, "uExposure"), hdrExposure);
        glUniform1f(glGetUniformLocation(progComposite, "uBloomIntensity"), bloomIntensity);
        glDrawArrays(GL_TRIANGLES, 0, 6);

        // ── Pass 4: FXAA → Backbuffer ──
        glBindFramebuffer(GL_FRAMEBUFFER, 0);
        glViewport(0, 0, gW, gH);
        glClear(GL_COLOR_BUFFER_BIT);
        glUseProgram(progFXAA);
        glActiveTexture(GL_TEXTURE0);
        glBindTexture(GL_TEXTURE_2D, fxaaFBO.colorTex);
        glUniform1i(glGetUniformLocation(progFXAA, "uTex"), 0);
        glUniform2f(glGetUniformLocation(progFXAA, "uTexelSize"), 1.0f / (float)gW, 1.0f / (float)gH);
        glDrawArrays(GL_TRIANGLES, 0, 6);

        glBindVertexArray(0);
        glEnable(GL_DEPTH_TEST);
        glDepthMask(GL_TRUE);
        glEnable(GL_BLEND);  // re-enable for next frame's scene render

        glfwSwapBuffers(window);
        glfwPollEvents();
    }

    glDeleteVertexArrays(1, &vaoP);
    glDeleteBuffers(1, &vboP);
    glDeleteVertexArrays(1, &vaoL);
    glDeleteBuffers(1, &vboL);
    glDeleteVertexArrays(1, &vaoT);
    glDeleteBuffers(1, &vboT);
    glDeleteVertexArrays(1, &vaoFL);
    glDeleteBuffers(1, &vboFL);
    glDeleteVertexArrays(1, &vaoGrid);
    glDeleteBuffers(1, &vboGrid);
    glDeleteVertexArrays(1, &vaoParticle);
    glDeleteBuffers(1, &vboParticle);

    glDeleteVertexArrays(1, &vaoBmpText);
    glDeleteBuffers(1, &vboBmpText);
    bmpFont.destroy();

    glDeleteProgram(progLines);
    glDeleteProgram(progPoints);
    glDeleteProgram(progGrid);
    glDeleteProgram(progBolt);
    glDeleteProgram(progSkyGlow);
    glDeleteProgram(progComposite);
    glDeleteProgram(progBrightPass);
    glDeleteProgram(progBlur);
    glDeleteProgram(progFXAA);
    glDeleteVertexArrays(1, &vaoBolt);
    glDeleteBuffers(1, &vboBolt);
    glDeleteVertexArrays(1, &vaoSkyQuad);
    glDeleteBuffers(1, &vboSkyQuad);
    destroyFBO(hdrFBO);
    destroyFBO(bloomFBO[0]); destroyFBO(bloomFBO[1]);
    destroyFBO(fxaaFBO);

    glfwTerminate();
}