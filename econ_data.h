#pragma once

#include <string>
#include <vector>
#include <fstream>
#include <iostream>
#include <nlohmann/json.hpp>
#include <glm/glm.hpp>

// ---------------------------------------------------------------------------
// Economic data structures for the Economy Map
// Loaded from economy.json (separate from config.json visual settings)
// ---------------------------------------------------------------------------

struct EconSource {
    std::string name;
    std::string url;
    std::string date;
    std::string type;  // "official", "research", "news"
};

struct EconReliability {
    int         score          = 5;    // 1-10
    std::string basis;
    std::string freshness;             // "daily", "monthly", "quarterly", "annual"
    std::string factOrOpinion;         // "fact", "opinion", "estimate"
};

struct EconBranch {
    std::string id;
    std::string name;                  // ASCII label for 3D (engFont.h)
    std::string name_kr;               // Korean name for web viewer
    std::string summary_3d;            // Ultra-short ASCII for 3D overlay

    std::string description_kr;        // Beginner-friendly Korean explanation
    std::string hidden_meaning_kr;     // What beginners miss
    std::string action_hint_kr;        // Actionable conclusion

    std::string value;                 // Current data value e.g. "+2.1%"
    std::string trend;                 // "up", "down", "stable"
    std::string time_horizon;          // "daily", "weekly", "monthly", "quarterly", "annual"

    std::vector<EconSource>  sources;
    EconReliability          reliability;
    std::vector<std::string> related;  // IDs of related nodes
};

struct EconCategory {
    std::string id;
    std::string name;                  // ASCII label for 3D
    std::string name_kr;
    std::string summary_3d;
    glm::vec3   color = glm::vec3(0.9f, 0.1f, 0.1f);
    std::vector<EconBranch> branches;  // Variable count per category
};

struct EconCenter {
    std::string id;
    std::string name;
    std::string name_kr;
    std::string summary_3d;
    std::string description_kr;
};

struct EconData {
    int         version = 1;
    std::string country;               // Country code e.g. "kr", "us"
    std::string country_kr;            // Country name in Korean e.g. "대한민국"
    std::string title;                 // English group title
    std::string title_kr;
    std::string lastUpdated;
    std::vector<EconCategory> categories;  // 5 pentagon categories
    EconCenter  center;
};

// ---------------------------------------------------------------------------
// JSON loader (same pattern as config.h)
// ---------------------------------------------------------------------------

static inline EconData loadEconData(const std::string& path) {
    EconData data;

    std::ifstream f(path);
    if (!f.is_open()) {
        std::cerr << "[EconData] Cannot open " << path << " -- using empty data\n";
        return data;
    }

    nlohmann::json j;
    try {
        f >> j;
    } catch (const nlohmann::json::parse_error& e) {
        std::cerr << "[EconData] JSON parse error: " << e.what() << "\n";
        return data;
    }

    auto safeStr = [](const nlohmann::json& obj, const char* key) -> std::string {
        if (obj.contains(key) && obj[key].is_string())
            return obj[key].get<std::string>();
        return "";
    };
    auto safeInt = [](const nlohmann::json& obj, const char* key, int def) -> int {
        if (obj.contains(key) && obj[key].is_number_integer())
            return obj[key].get<int>();
        return def;
    };

    data.version     = safeInt(j, "version", 1);
    data.country     = safeStr(j, "country");
    data.country_kr  = safeStr(j, "country_kr");
    data.title       = safeStr(j, "title");
    data.title_kr    = safeStr(j, "title_kr");
    data.lastUpdated = safeStr(j, "lastUpdated");

    // Center node
    if (j.contains("center") && j["center"].is_object()) {
        auto& c = j["center"];
        data.center.id           = safeStr(c, "id");
        data.center.name         = safeStr(c, "name");
        data.center.name_kr      = safeStr(c, "name_kr");
        data.center.summary_3d   = safeStr(c, "summary_3d");
        data.center.description_kr = safeStr(c, "description_kr");
    }

    // Categories
    if (j.contains("categories") && j["categories"].is_array()) {
        for (auto& cj : j["categories"]) {
            EconCategory cat;
            cat.id         = safeStr(cj, "id");
            cat.name       = safeStr(cj, "name");
            cat.name_kr    = safeStr(cj, "name_kr");
            cat.summary_3d = safeStr(cj, "summary_3d");

            if (cj.contains("color") && cj["color"].is_array() && cj["color"].size() >= 3) {
                cat.color.r = cj["color"][0].get<float>();
                cat.color.g = cj["color"][1].get<float>();
                cat.color.b = cj["color"][2].get<float>();
            }

            // Branches
            if (cj.contains("branches") && cj["branches"].is_array()) {
                for (auto& bj : cj["branches"]) {
                    EconBranch br;
                    br.id                = safeStr(bj, "id");
                    br.name              = safeStr(bj, "name");
                    br.name_kr           = safeStr(bj, "name_kr");
                    br.summary_3d        = safeStr(bj, "summary_3d");
                    br.description_kr    = safeStr(bj, "description_kr");
                    br.hidden_meaning_kr = safeStr(bj, "hidden_meaning_kr");
                    br.action_hint_kr    = safeStr(bj, "action_hint_kr");
                    br.value             = safeStr(bj, "value");
                    br.trend             = safeStr(bj, "trend");
                    br.time_horizon      = safeStr(bj, "time_horizon");

                    // Sources
                    if (bj.contains("sources") && bj["sources"].is_array()) {
                        for (auto& sj : bj["sources"]) {
                            EconSource src;
                            src.name = safeStr(sj, "name");
                            src.url  = safeStr(sj, "url");
                            src.date = safeStr(sj, "date");
                            src.type = safeStr(sj, "type");
                            br.sources.push_back(std::move(src));
                        }
                    }

                    // Reliability
                    if (bj.contains("reliability") && bj["reliability"].is_object()) {
                        auto& rj = bj["reliability"];
                        br.reliability.score         = safeInt(rj, "score", 5);
                        br.reliability.basis         = safeStr(rj, "basis");
                        br.reliability.freshness     = safeStr(rj, "freshness");
                        br.reliability.factOrOpinion = safeStr(rj, "factOrOpinion");
                    }

                    // Related nodes
                    if (bj.contains("related") && bj["related"].is_array()) {
                        for (auto& r : bj["related"]) {
                            if (r.is_string())
                                br.related.push_back(r.get<std::string>());
                        }
                    }

                    cat.branches.push_back(std::move(br));
                }
            }

            data.categories.push_back(std::move(cat));
        }
    }

    int totalBranches = 0;
    for (auto& c : data.categories) totalBranches += (int)c.branches.size();
    std::cerr << "[EconData] Loaded " << path
              << " — " << data.categories.size() << " categories, "
              << totalBranches << " branches\n";

    return data;
}
