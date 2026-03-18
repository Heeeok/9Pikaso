#include <glad/glad.h>
#include <GLFW/glfw3.h>
#include <glm/glm.hpp>
#include <glm/gtc/matrix_transform.hpp>
#include <glm/gtc/type_ptr.hpp>

#include <vector>
#include <random>
#include <unordered_map>
#include <algorithm>
#include <iostream>



#include <cmath>

static inline float clampf(float v,float lo,float hi){ return v<lo?lo:(v>hi?hi:v); }
static inline int clampi(int v,int lo,int hi){ return v<lo?lo:(v>hi?hi:v); }

// -----------------------------
// Mouse-driven orbit camera
// -----------------------------
static int gW = 1000, gH = 800;
static float gYaw = 0.45f;
static float gPitch = 0.25f;
static float gDist = 10.0f;
static bool gDragging = false;
static double gLastX = 0.0, gLastY = 0.0;

static void framebuffer_size_callback(GLFWwindow*, int w, int h) {
    gW = std::max(1, w);
    gH = std::max(1, h);
    glViewport(0, 0, gW, gH);
}

static void mouse_button_callback(GLFWwindow* win, int button, int action, int /*mods*/) {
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
    gDist -= (float)yoff * 0.6f;
    gDist = clampf(gDist, 2.5f, 35.0f);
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
uniform mat4 uMVP;
out vec4 vCol;
void main(){
    gl_Position = uMVP * vec4(aPos, 1.0);
    vCol = aCol;
    // small depth-aware points
    float w = max(gl_Position.w, 0.001);
    gl_PointSize = clamp(12.0 / w, 1.5, 6.5);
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

static const char* kFS_POINTS = R"(
#version 330 core
in vec4 vCol;
out vec4 FragColor;
void main(){
    vec2 p = gl_PointCoord * 2.0 - 1.0;
    float r2 = dot(p,p);
    float a = smoothstep(1.0, 0.0, r2);
    FragColor = vec4(vCol.rgb, vCol.a * a);
}
)";


// =========================================================
// CHAOS NETWORK (nodes/edges simulation + helpers)
// =========================================================
static std::mt19937 rng((uint32_t)std::random_device{}());
static inline float frand(){ static std::uniform_real_distribution<float> U(0.f,1.f); return U(rng); }
static inline float frand(float a,float b){ std::uniform_real_distribution<float> U(a,b); return U(rng); }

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
    // 3-color palette: Red, TRON Blue, TRON Red
    // (tuned to look neon-ish against dark background)
    static const glm::vec3 P[3] = {
        {1.00f, 0.20f, 0.20f}, // Red
        {0.05f, 0.85f, 1.00f}, // TRON Blue (cyan)
        {1.00f, 0.15f, 0.55f}  // TRON Red (hot magenta-red)
    };
    int idx = (int)std::floor(frand() * 3.0f);
    idx = clampi(idx, 0, 2);
    return P[idx];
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


// =========================================================
// END CHAOS NETWORK (helpers)
// =========================================================

int main(){

    glfwInit();
    glfwWindowHint(GLFW_CONTEXT_VERSION_MAJOR,3);
    glfwWindowHint(GLFW_CONTEXT_VERSION_MINOR,3);
    glfwWindowHint(GLFW_OPENGL_PROFILE,GLFW_OPENGL_CORE_PROFILE);
    glfwWindowHint(GLFW_OPENGL_FORWARD_COMPAT,GL_TRUE);

    GLFWwindow* window=glfwCreateWindow(1000,800,"Chaos Network",nullptr,nullptr);
    glfwMakeContextCurrent(window);

    glfwSetFramebufferSizeCallback(window, framebuffer_size_callback);
    glfwSetMouseButtonCallback(window, mouse_button_callback);
    glfwSetCursorPosCallback(window, cursor_pos_callback);
    glfwSetScrollCallback(window, scroll_callback);

    gladLoadGLLoader((GLADloadproc)glfwGetProcAddress);

    glEnable(GL_DEPTH_TEST);
    glEnable(GL_BLEND);
    glBlendFunc(GL_SRC_ALPHA,GL_ONE_MINUS_SRC_ALPHA);
    glEnable(GL_PROGRAM_POINT_SIZE);

    // Build shader programs
    GLuint vs = compileShader(GL_VERTEX_SHADER, kVS);
    GLuint fsLines = compileShader(GL_FRAGMENT_SHADER, kFS);
    GLuint fsPts   = compileShader(GL_FRAGMENT_SHADER, kFS_POINTS);
    GLuint progLines = linkProgram(vs, fsLines);
    GLuint progPoints = linkProgram(vs, fsPts);
    glDeleteShader(vs);
    glDeleteShader(fsLines);
    glDeleteShader(fsPts);


    // =========================================================
    // CHAOS NETWORK (core)
    // - spawn / life / births / deaths
    // - edge building rules
    // - vertex generation for nodes + edges
    // =========================================================

    const int INITIAL_N=1500;
    const int MAX_N=5000;
    const float BOUND_R=3.6f;

    std::vector<Node> nodes;
    nodes.reserve(MAX_N);

    auto spawn=[&](glm::vec3 p,int lifeHint,bool forced){
        if((int)nodes.size()>=MAX_N) return;
        Node n;
        n.pos=p;
        n.vel=glm::vec3(0);
        n.col=randColor();
        n.maxLife=forced?lifeHint:sampleLife();
        n.life=n.maxLife;
        nodes.push_back(n);
    };

    for(int i=0;i<INITIAL_N;i++){
        glm::vec3 p(frand(-1,1),frand(-1,1),frand(-1,1));
        if(glm::length(p)<1e-4f) p=glm::vec3(1,0,0);
        p=glm::normalize(p)*(0.2f+0.9f*frand());
        spawn(p*BOUND_R*0.9f,0,false);
    }

    std::vector<std::vector<int>> adj(MAX_N);

    auto rebuildEdges=[&](){

        for(auto&v:adj) v.clear();

        float cellSize=0.55f;
        std::unordered_map<CellKey,std::vector<int>,CellKeyHash> grid;
        grid.reserve(nodes.size()*2);

        for(int i=0;i<(int)nodes.size();i++)
            grid[cellOf(nodes[i].pos,cellSize)].push_back(i);

        auto link=[&](int a,int b){
            if(a==b) return;
            if(std::find(adj[a].begin(),adj[a].end(),b)!=adj[a].end()) return;
            adj[a].push_back(b);
            adj[b].push_back(a);
        };

        for(int i=0;i<(int)nodes.size();i++){

            std::vector<std::pair<float,int>> cand;
            CellKey c=cellOf(nodes[i].pos,cellSize);

            for(int dz=-2;dz<=2;dz++)
            for(int dy=-2;dy<=2;dy++)
            for(int dx=-2;dx<=2;dx++){
                CellKey ck{c.x+dx,c.y+dy,c.z+dz};
                auto it=grid.find(ck);
                if(it==grid.end()) continue;
                for(int j:it->second){
                    if(j==i) continue;
                    glm::vec3 d=nodes[i].pos-nodes[j].pos;
                    cand.push_back({glm::dot(d,d),j});
                }
            }

            std::sort(cand.begin(),cand.end(),
                [](auto&a,auto&b){return a.first<b.first;});

            if(cand.empty()) continue;

            link(i,cand[0].second);

            std::vector<int> mid;
            for(int k=1;k<(int)cand.size()&&k<=5;k++)
                mid.push_back(cand[k].second);
            std::shuffle(mid.begin(),mid.end(),rng);
            for(int k=0;k<3&&k<(int)mid.size();k++)
                link(i,mid[k]);

            std::vector<int> far;
            for(int k=6;k<(int)cand.size()&&k<=105;k++)
                far.push_back(cand[k].second);
            std::shuffle(far.begin(),far.end(),rng);
            for(int k=0;k<5&&k<(int)far.size();k++)
                link(i,far[k]);
        }
    };

    auto spawnOnDeath=[&](Node mother){
        if((int)nodes.size()>=MAX_N) return;
        float norm=(float)mother.maxLife/100000.f;
        float prob=0.05f+0.8f*std::pow(norm,0.7f);
        if(frand()>prob) return;

        int kids=1+(int)(8*std::pow(norm,0.8f));
        kids=clampi(kids,1,10);

        int upper=std::max(100,mother.maxLife-1);

        for(int i=0;i<kids;i++){
            if((int)nodes.size()>=MAX_N) break;
            glm::vec3 j(frand(-1,1),frand(-1,1),frand(-1,1));
            j=glm::normalize(j)*frand(0.05f,0.35f);
            int childLife=std::min(sampleLife(),upper);
            spawn(mother.pos+j,childLife,true);
        }
    };

    GLuint vaoP,vboP,vaoL,vboL;
    glGenVertexArrays(1,&vaoP);
    glGenBuffers(1,&vboP);
    glBindVertexArray(vaoP);
    glBindBuffer(GL_ARRAY_BUFFER,vboP);
    glBufferData(GL_ARRAY_BUFFER,MAX_N*7*sizeof(float),nullptr,GL_STREAM_DRAW);
    glVertexAttribPointer(0,3,GL_FLOAT,GL_FALSE,7*sizeof(float),(void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1,4,GL_FLOAT,GL_FALSE,7*sizeof(float),(void*)(3*sizeof(float)));
    glEnableVertexAttribArray(1);

    glGenVertexArrays(1,&vaoL);
    glGenBuffers(1,&vboL);
    glBindVertexArray(vaoL);
    glBindBuffer(GL_ARRAY_BUFFER,vboL);
    glBufferData(GL_ARRAY_BUFFER,MAX_N*18*7*sizeof(float),nullptr,GL_STREAM_DRAW);
    glVertexAttribPointer(0,3,GL_FLOAT,GL_FALSE,7*sizeof(float),(void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1,4,GL_FLOAT,GL_FALSE,7*sizeof(float),(void*)(3*sizeof(float)));
    glEnableVertexAttribArray(1);

    // -----------------------------
    // TRON-style floor grid (XZ plane)
    // -----------------------------
    GLuint vaoG, vboG;
    glGenVertexArrays(1, &vaoG);
    glGenBuffers(1, &vboG);
    glBindVertexArray(vaoG);
    glBindBuffer(GL_ARRAY_BUFFER, vboG);

    // Build grid vertices once (pos.xyz + col.rgba)
    std::vector<float> gridVerts;
    gridVerts.reserve(200000);

    const float gridY = -BOUND_R * 0.85f;      // floor height
    const float gridHalf = 16.0f;              // half-size of grid
    const float gridStep = 0.5f;               // spacing

    // TRON cyan
    const glm::vec3 gridC = glm::vec3(0.05f, 0.85f, 1.00f);

    auto pushV = [&](float x, float y, float z, float a){
        gridVerts.push_back(x);
        gridVerts.push_back(y);
        gridVerts.push_back(z);
        gridVerts.push_back(gridC.r);
        gridVerts.push_back(gridC.g);
        gridVerts.push_back(gridC.b);
        gridVerts.push_back(a);
    };

    // Lines parallel to X (varying Z)
    for (float z = -gridHalf; z <= gridHalf + 1e-6f; z += gridStep) {
        float t = std::abs(z) / gridHalf;
        float a = 0.45f * (1.0f - clampf(t, 0.0f, 1.0f)) + 0.08f; // fade outward
        if (std::abs(z) < 1e-6f) a = 0.75f; // center line brighter
        pushV(-gridHalf, gridY, z, a);
        pushV( gridHalf, gridY, z, a);
    }

    // Lines parallel to Z (varying X)
    for (float x = -gridHalf; x <= gridHalf + 1e-6f; x += gridStep) {
        float t = std::abs(x) / gridHalf;
        float a = 0.45f * (1.0f - clampf(t, 0.0f, 1.0f)) + 0.08f;
        if (std::abs(x) < 1e-6f) a = 0.75f;
        pushV(x, gridY, -gridHalf, a);
        pushV(x, gridY,  gridHalf, a);
    }

    glBufferData(GL_ARRAY_BUFFER, gridVerts.size() * sizeof(float), gridVerts.data(), GL_STATIC_DRAW);
    glVertexAttribPointer(0, 3, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)0);
    glEnableVertexAttribArray(0);
    glVertexAttribPointer(1, 4, GL_FLOAT, GL_FALSE, 7 * sizeof(float), (void*)(3 * sizeof(float)));
    glEnableVertexAttribArray(1);

    glBindVertexArray(0);

    double last=glfwGetTime();
    bool edgesDirty = true; // build once, then only rebuild when births/deaths happen

    while(!glfwWindowShouldClose(window)){

        double now=glfwGetTime();
        float dt=clampf((float)(now-last),0.f,0.033f);
        last=now;

        // dt-based life ticking (prevents instant mass-death)
        // LIFE_TICK_RATE = how many life units are consumed per second.
        // With 10..100000 life, 10 means ~1 second when rate=10.
        static float lifeAccum = 0.0f;
        const float LIFE_TICK_RATE = 1.0f;
        lifeAccum += dt * LIFE_TICK_RATE;
        int ticks = (int)lifeAccum;
        if (ticks > 0) lifeAccum -= (float)ticks;

        for(int i=0;i<(int)nodes.size();i++){
            nodes[i].vel+=flowField(nodes[i].pos,now)*0.6f*dt;
            nodes[i].vel*=std::pow(0.9f,dt*60.f);
            nodes[i].pos+=nodes[i].vel*dt;

            float len=glm::length(nodes[i].pos);
            if(len>BOUND_R){
                glm::vec3 n=nodes[i].pos/len;
                nodes[i].pos=n*BOUND_R;
            }

            if (ticks > 0) nodes[i].life -= ticks;
        }

        bool changed = false;
        for(int i=0;i<(int)nodes.size();i++){
            if(nodes[i].life<=0){
                Node mother=nodes[i];
                nodes[i]=nodes.back();
                nodes.pop_back();
                spawnOnDeath(mother);
                changed = true;
                i--;
            }
        }

        // Rebuild edges only when the node set changes (birth/death), otherwise keep lines fixed
        if (edgesDirty || changed) {
            rebuildEdges();
            edgesDirty = false;
        }

        std::vector<float> pointVerts;
        std::vector<float> lineVerts;

        for(int i=0;i<(int)nodes.size();i++){
            pointVerts.insert(pointVerts.end(),
            {nodes[i].pos.x,nodes[i].pos.y,nodes[i].pos.z,
             nodes[i].col.r,nodes[i].col.g,nodes[i].col.b,1.f});
        }

        for(int i=0;i<(int)nodes.size();i++){
            for(int j:adj[i]){
                if(j<=i) continue;
                glm::vec3 mid=0.5f*(nodes[i].col+nodes[j].col);
                float alpha=0.25f;
                lineVerts.insert(lineVerts.end(),
                {nodes[i].pos.x,nodes[i].pos.y,nodes[i].pos.z,
                 mid.r,mid.g,mid.b,alpha});
                lineVerts.insert(lineVerts.end(),
                {nodes[j].pos.x,nodes[j].pos.y,nodes[j].pos.z,
                 mid.r,mid.g,mid.b,alpha});
            }
        }

        glBindBuffer(GL_ARRAY_BUFFER,vboP);
        glBufferSubData(GL_ARRAY_BUFFER,0,pointVerts.size()*sizeof(float),pointVerts.data());

        glBindBuffer(GL_ARRAY_BUFFER,vboL);
        glBufferSubData(GL_ARRAY_BUFFER,0,lineVerts.size()*sizeof(float),lineVerts.data());

        // =========================================================
        // END CHAOS NETWORK (core)
        // =========================================================

        glClearColor(0.03f,0.03f,0.04f,1.f);
        glClear(GL_COLOR_BUFFER_BIT|GL_DEPTH_BUFFER_BIT);

        // MVP (mouse-driven orbit camera)
        float aspect = (float)gW / (float)gH;
        glm::mat4 proj = glm::perspective(glm::radians(55.0f), aspect, 0.1f, 100.0f);

        glm::vec3 camPos;
        camPos.x = std::cos(gYaw) * std::cos(gPitch) * gDist;
        camPos.y = std::sin(gPitch) * gDist;
        camPos.z = std::sin(gYaw) * std::cos(gPitch) * gDist;

        glm::mat4 view = glm::lookAt(camPos, glm::vec3(0,0,0), glm::vec3(0,1,0));
        glm::mat4 mvp = proj * view;

        // Floor grid (draw first)
        glUseProgram(progLines);
        glUniformMatrix4fv(glGetUniformLocation(progLines, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glBindVertexArray(vaoG);
        glLineWidth(1.0f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(gridVerts.size() / 7));

        // Lines
        glUseProgram(progLines);
        glUniformMatrix4fv(glGetUniformLocation(progLines, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glBindVertexArray(vaoL);
        glLineWidth(1.0f);
        glDrawArrays(GL_LINES, 0, (GLsizei)(lineVerts.size()/7));

        // Points
        glUseProgram(progPoints);
        glUniformMatrix4fv(glGetUniformLocation(progPoints, "uMVP"), 1, GL_FALSE, glm::value_ptr(mvp));
        glBindVertexArray(vaoP);
        glDrawArrays(GL_POINTS, 0, (GLsizei)(pointVerts.size()/7));

        glBindVertexArray(0);

        glfwSwapBuffers(window);
        glfwPollEvents();
    }

    glDeleteVertexArrays(1, &vaoG);
    glDeleteBuffers(1, &vboG);

    glDeleteProgram(progLines);
    glDeleteProgram(progPoints);

    glfwTerminate();
}