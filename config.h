#pragma once

#include <string>
#include <vector>
#include <unordered_map>
#include <filesystem>
#include <fstream>
#include <iostream>
#include <nlohmann/json.hpp>
#include <glm/glm.hpp>

struct ViewPreset {
    float yaw      = 0.45f;
    float pitch    = 0.55f;
    float dist     = 16.0f;
    int   viewMode = 0;
    std::string note;
};

struct ClusterCfg {
    std::string id;
    std::string title;
    std::string dataFile;
    glm::vec3   centerColor   = glm::vec3(1.0f, 0.2f, 0.2f);
    glm::vec3   offset        = glm::vec3(0.0f);
    bool        autoOffset    = false;
    bool        liveReload    = false;
    std::string autoFetchScript;
    int         polygonOverride = -1;   // -1 = auto (from data), >0 = force N
    float       polygonRadius   = 5.0f;
};

struct PikasoConfig {
    // Node names: internal index -> display label
    std::unordered_map<int, std::string> nodeNames;

    // Far-zoom center title
    std::string groupTitle = "NODEGROUP 1";

    // Highlight / leader-line
    bool   highlightEnabled   = true;
    float  highlightAlpha     = 0.28f;
    float  endUpOffset        = 0.03f;
    float  endFwdOffset       = 0.01f;
    float  startFwdOffset     = 0.02f;

    // Label scale
    float  baseScaleMin       = 0.09f;
    float  baseScaleMax       = 0.22f;
    float  baseScaleMul       = 1.0f;
    float  branchScaleMul     = 0.62f;
    float  branchScaleMin     = 0.055f;
    float  branchScaleMax     = 0.14f;

    // Branch layout (requires restart)
    int    branchesPerParent  = 6;
    float  spreadDeg          = 26.0f;
    float  rMin               = 1.40f;
    float  rMax               = 3.80f;

    // Camera / zoom
    float  maxDist            = 120.0f;
    float  exitFocusDist      = 60.0f;
    float  motherZoom         = 45.0f;

    // Camera orbit & animation
    float  initYaw            = 0.45f;   // starting yaw (radians)
    float  initPitch          = 0.25f;   // starting pitch (radians)
    float  initDist           = 14.0f;   // starting distance
    float  spinSpeed          = 0.15f;   // auto-rotate speed (rad/s)
    float  pitchSway          = 0.03f;   // pitch sway amplitude (mode 0)
    float  flyDuration        = 0.85f;   // node click fly-to duration (s)
    // Camera position bias (added on top of orbit offset)
    float  camOffsetX         = 0.0f;
    float  camOffsetY         = 0.0f;
    float  camOffsetZ         = 0.0f;

    // View presets (keys "1".."4")
    std::unordered_map<std::string, ViewPreset> viewPresets;

    // Layout (Phase 2: polygon auto)
    int    layoutPolygon      = -1;   // -1 = auto (from data), >0 = force N
    float  polygonRadius      = 5.0f;

    // Multi-cluster configuration
    std::vector<ClusterCfg> clusters;

    bool   skipIntroWave      = false;

    int    version            = 1;
};

static inline PikasoConfig loadConfig(const std::string& path) {
    PikasoConfig cfg;

    std::ifstream f(path);
    if (!f.is_open()) {
        std::cerr << "[Config] Cannot open " << path << " -- using defaults\n";
        return cfg;
    }

    nlohmann::json j;
    try {
        f >> j;
    } catch (const nlohmann::json::parse_error& e) {
        std::cerr << "[Config] JSON parse error: " << e.what() << " -- using defaults\n";
        return cfg;
    }

    if (j.contains("version") && j["version"].is_number_integer())
        cfg.version = j["version"].get<int>();

    if (j.contains("groupTitle") && j["groupTitle"].is_string())
        cfg.groupTitle = j["groupTitle"].get<std::string>();

    // nodeNames
    if (j.contains("nodeNames") && j["nodeNames"].is_object()) {
        for (auto& [key, val] : j["nodeNames"].items()) {
            if (val.is_string()) {
                try {
                    int idx = std::stoi(key);
                    cfg.nodeNames[idx] = val.get<std::string>();
                } catch (...) {}
            }
        }
    }

    // highlight
    if (j.contains("highlight") && j["highlight"].is_object()) {
        auto& h = j["highlight"];
        if (h.contains("enabled") && h["enabled"].is_boolean())
            cfg.highlightEnabled = h["enabled"].get<bool>();
        if (h.contains("alpha") && h["alpha"].is_number())
            cfg.highlightAlpha = h["alpha"].get<float>();
        if (h.contains("endUpOffset") && h["endUpOffset"].is_number())
            cfg.endUpOffset = h["endUpOffset"].get<float>();
        if (h.contains("endFwdOffset") && h["endFwdOffset"].is_number())
            cfg.endFwdOffset = h["endFwdOffset"].get<float>();
        if (h.contains("startFwdOffset") && h["startFwdOffset"].is_number())
            cfg.startFwdOffset = h["startFwdOffset"].get<float>();
    }

    // labels
    if (j.contains("labels") && j["labels"].is_object()) {
        auto& lb = j["labels"];
        if (lb.contains("baseScaleMin") && lb["baseScaleMin"].is_number())
            cfg.baseScaleMin = lb["baseScaleMin"].get<float>();
        if (lb.contains("baseScaleMax") && lb["baseScaleMax"].is_number())
            cfg.baseScaleMax = lb["baseScaleMax"].get<float>();
        if (lb.contains("baseScaleMul") && lb["baseScaleMul"].is_number())
            cfg.baseScaleMul = lb["baseScaleMul"].get<float>();
        if (lb.contains("branchScaleMul") && lb["branchScaleMul"].is_number())
            cfg.branchScaleMul = lb["branchScaleMul"].get<float>();
        if (lb.contains("branchScaleMin") && lb["branchScaleMin"].is_number())
            cfg.branchScaleMin = lb["branchScaleMin"].get<float>();
        if (lb.contains("branchScaleMax") && lb["branchScaleMax"].is_number())
            cfg.branchScaleMax = lb["branchScaleMax"].get<float>();
    }

    // branchLayout
    if (j.contains("branchLayout") && j["branchLayout"].is_object()) {
        auto& bl = j["branchLayout"];
        if (bl.contains("branchesPerParent") && bl["branchesPerParent"].is_number_integer())
            cfg.branchesPerParent = bl["branchesPerParent"].get<int>();
        if (bl.contains("spreadDeg") && bl["spreadDeg"].is_number())
            cfg.spreadDeg = bl["spreadDeg"].get<float>();
        if (bl.contains("rMin") && bl["rMin"].is_number())
            cfg.rMin = bl["rMin"].get<float>();
        if (bl.contains("rMax") && bl["rMax"].is_number())
            cfg.rMax = bl["rMax"].get<float>();
    }

    // camera
    if (j.contains("camera") && j["camera"].is_object()) {
        auto& cam = j["camera"];
        if (cam.contains("maxDist") && cam["maxDist"].is_number())
            cfg.maxDist = cam["maxDist"].get<float>();
        if (cam.contains("exitFocusDist") && cam["exitFocusDist"].is_number())
            cfg.exitFocusDist = cam["exitFocusDist"].get<float>();
        if (cam.contains("motherZoom") && cam["motherZoom"].is_number())
            cfg.motherZoom = cam["motherZoom"].get<float>();
        if (cam.contains("initYaw") && cam["initYaw"].is_number())
            cfg.initYaw = cam["initYaw"].get<float>();
        if (cam.contains("initPitch") && cam["initPitch"].is_number())
            cfg.initPitch = cam["initPitch"].get<float>();
        if (cam.contains("initDist") && cam["initDist"].is_number())
            cfg.initDist = cam["initDist"].get<float>();
        if (cam.contains("spinSpeed") && cam["spinSpeed"].is_number())
            cfg.spinSpeed = cam["spinSpeed"].get<float>();
        if (cam.contains("pitchSway") && cam["pitchSway"].is_number())
            cfg.pitchSway = cam["pitchSway"].get<float>();
        if (cam.contains("flyDuration") && cam["flyDuration"].is_number())
            cfg.flyDuration = cam["flyDuration"].get<float>();
        if (cam.contains("camOffsetX") && cam["camOffsetX"].is_number())
            cfg.camOffsetX = cam["camOffsetX"].get<float>();
        if (cam.contains("camOffsetY") && cam["camOffsetY"].is_number())
            cfg.camOffsetY = cam["camOffsetY"].get<float>();
        if (cam.contains("camOffsetZ") && cam["camOffsetZ"].is_number())
            cfg.camOffsetZ = cam["camOffsetZ"].get<float>();
    }

    // viewPresets
    if (j.contains("viewPresets") && j["viewPresets"].is_object()) {
        for (auto& [key, val] : j["viewPresets"].items()) {
            ViewPreset vp;
            if (val.contains("yaw") && val["yaw"].is_number())
                vp.yaw = val["yaw"].get<float>();
            if (val.contains("pitch") && val["pitch"].is_number())
                vp.pitch = val["pitch"].get<float>();
            if (val.contains("dist") && val["dist"].is_number())
                vp.dist = val["dist"].get<float>();
            if (val.contains("viewMode") && val["viewMode"].is_number_integer())
                vp.viewMode = val["viewMode"].get<int>();
            if (val.contains("note") && val["note"].is_string())
                vp.note = val["note"].get<std::string>();
            cfg.viewPresets[key] = vp;
        }
    }

    // layout (extended branchLayout)
    if (j.contains("layout") && j["layout"].is_object()) {
        auto& lo = j["layout"];
        if (lo.contains("spreadDeg") && lo["spreadDeg"].is_number())
            cfg.spreadDeg = lo["spreadDeg"].get<float>();
        if (lo.contains("rMin") && lo["rMin"].is_number())
            cfg.rMin = lo["rMin"].get<float>();
        if (lo.contains("rMax") && lo["rMax"].is_number())
            cfg.rMax = lo["rMax"].get<float>();
        if (lo.contains("polygonRadius") && lo["polygonRadius"].is_number())
            cfg.polygonRadius = lo["polygonRadius"].get<float>();
        // polygon: "auto" or integer
        if (lo.contains("polygon")) {
            if (lo["polygon"].is_number_integer())
                cfg.layoutPolygon = lo["polygon"].get<int>();
            else
                cfg.layoutPolygon = -1; // "auto"
        }
    }

    // clusters
    if (j.contains("clusters") && j["clusters"].is_array()) {
        for (auto& jc : j["clusters"]) {
            ClusterCfg cc;
            if (jc.contains("id") && jc["id"].is_string())
                cc.id = jc["id"].get<std::string>();
            if (jc.contains("title") && jc["title"].is_string())
                cc.title = jc["title"].get<std::string>();
            if (jc.contains("dataFile") && jc["dataFile"].is_string())
                cc.dataFile = jc["dataFile"].get<std::string>();
            if (jc.contains("centerColor") && jc["centerColor"].is_array() && jc["centerColor"].size() == 3)
                cc.centerColor = glm::vec3(jc["centerColor"][0].get<float>(),
                                           jc["centerColor"][1].get<float>(),
                                           jc["centerColor"][2].get<float>());
            if (jc.contains("offset")) {
                if (jc["offset"].is_array() && jc["offset"].size() == 3) {
                    cc.offset = glm::vec3(jc["offset"][0].get<float>(),
                                          jc["offset"][1].get<float>(),
                                          jc["offset"][2].get<float>());
                    cc.autoOffset = false;
                } else if (jc["offset"].is_string()) {
                    cc.autoOffset = true;
                }
            }
            if (jc.contains("autoOffset") && jc["autoOffset"].is_boolean())
                cc.autoOffset = jc["autoOffset"].get<bool>();
            if (jc.contains("liveReload") && jc["liveReload"].is_boolean())
                cc.liveReload = jc["liveReload"].get<bool>();
            if (jc.contains("autoFetchScript") && jc["autoFetchScript"].is_string())
                cc.autoFetchScript = jc["autoFetchScript"].get<std::string>();
            if (jc.contains("polygonRadius") && jc["polygonRadius"].is_number())
                cc.polygonRadius = jc["polygonRadius"].get<float>();
            if (jc.contains("polygon")) {
                if (jc["polygon"].is_number_integer())
                    cc.polygonOverride = jc["polygon"].get<int>();
                else
                    cc.polygonOverride = -1;
            }
            cfg.clusters.push_back(cc);
        }
    }

    // debug options
    if (j.contains("skipIntroWave") && j["skipIntroWave"].is_boolean())
        cfg.skipIntroWave = j["skipIntroWave"].get<bool>();

    std::cerr << "[Config] Loaded " << path << " (v" << cfg.version << ")\n";
    return cfg;
}

struct ConfigWatcher {
    std::string path;
    std::filesystem::file_time_type lastModTime;
    double lastCheckTime = 0.0;
    double pollInterval  = 0.75;

    void init(const std::string& configPath) {
        path = configPath;
        try {
            lastModTime = std::filesystem::last_write_time(path);
        } catch (...) {}
        lastCheckTime = 0.0;
    }

    bool checkForChanges(double currentTime) {
        if (currentTime - lastCheckTime < pollInterval)
            return false;
        lastCheckTime = currentTime;

        try {
            auto mt = std::filesystem::last_write_time(path);
            if (mt != lastModTime) {
                lastModTime = mt;
                return true;
            }
        } catch (...) {}
        return false;
    }
};
