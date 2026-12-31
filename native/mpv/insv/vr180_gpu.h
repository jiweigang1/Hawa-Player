#pragma once
// DJI OSV VR180：将两路标定鱼眼图投射为左右排列的半等距柱状帧。
// 独立于 Stitcher：没有 360 度接缝，也不使用相机姿态视角。
#include "insv_lens.h"
#include <array>
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl3.h>
#include <GLES2/gl2ext.h>
#include <android/hardware_buffer.h>
#include <android/log.h>

namespace quest::insv {
struct Vr180Source { AHardwareBuffer* buffer; int width, height; };

class Vr180Stitcher {
    static constexpr const char* kPlace = R"(#version 300 es
#extension GL_OES_EGL_image_external_essl3 : enable
precision highp float;
uniform mat3 turn[2];
uniform vec2 focal[2], centre[2], area[2];
uniform vec4 k[2], bent[2], prism[2], inside[2];
uniform float xi[2], angular[2], fifth[2];
uniform highp int eye; // 顶点与片元阶段必须使用相同精度，Adreno 才允许链接
vec2 place(int n, vec3 v) {
    vec3 d = turn[n] * v;
    float across = length(d.xy);
    vec2 q = angular[n] > 0.0 ? atan(across, d.z) / max(across, 1e-6) * d.xy : d.xy / (d.z + xi[n]);
    float r = dot(q, q);
    vec2 p = (1.0 + r * (k[n].x + r * (k[n].y + r * (k[n].z + r * (k[n].w + r * fifth[n]))))) * q;
    if (angular[n] > 0.0) { q = p; r = dot(q, q); }
    vec2 t = bent[n].xy + bent[n].zw * r;
    p += (r + 2.0 * q * q) * t + 2.0 * q.x * q.y * t.yx + r * (prism[n].xy + prism[n].zw * r);
    return centre[n] + focal[n] * p;
}
)";
    static constexpr const char* kVertex = R"(
uniform bool flip;
uniform ivec3 net; // columns, rows, first row
out vec2 where;
void main() {
    vec2 at = vec2(gl_VertexID >> 1, net.z + gl_InstanceID + (gl_VertexID & 1)) / vec2(net.xy);
    gl_Position = vec4(at.x + float(eye) - 1.0, at.y * 2.0 - 1.0, 0.0, 1.0);
    if (flip) at.y = 1.0 - at.y;
    // HALF_EQUIRECT：每眼水平覆盖 -90°..+90°，半幅中心正对前方。
    float longitude = (at.x - 0.5) * 3.14159265359;
    float latitude = (0.5 - at.y) * 3.14159265359;
    float level = cos(latitude);
    where = place(eye, vec3(level * sin(longitude), -sin(latitude), level * cos(longitude)));
})";
    static constexpr const char* kFragment = R"(
uniform mediump samplerExternalOES first, second;
in vec2 where;
out mediump vec4 colour;
void main() {
    vec2 at = clamp(where, inside[eye].xy, inside[eye].zw) * area[eye];
    colour = vec4(eye == 0 ? texture(first, at).rgb : texture(second, at).rgb, 1.0);
})";

    PFNEGLGETNATIVECLIENTBUFFERANDROIDPROC client = nullptr;
    PFNEGLCREATEIMAGEKHRPROC create = nullptr;
    PFNEGLDESTROYIMAGEKHRPROC destroy = nullptr;
    PFNGLEGLIMAGETARGETTEXTURE2DOESPROC target = nullptr;
    GLuint program = 0, textures[2] = {};
    struct Locations {
        GLint first = -1, second = -1, turn = -1, focal = -1, centre = -1, area = -1, inside = -1;
        GLint k = -1, bent = -1, prism = -1, xi = -1, angular = -1, fifth = -1;
        GLint flip = -1, net = -1, eye = -1;
    } uniform;
    bool refused = false;

    static GLuint build() {
        const char* const vertex[2] = {kPlace, kVertex};
        const char* const fragment[2] = {kPlace, kFragment};
        const GLuint built = glCreateProgram();
        for (const GLenum type : {GL_VERTEX_SHADER, GL_FRAGMENT_SHADER}) {
            const GLuint shader = glCreateShader(type);
            glShaderSource(shader, 2, type == GL_VERTEX_SHADER ? vertex : fragment, nullptr);
            glCompileShader(shader);
            GLint ok = 0;
            glGetShaderiv(shader, GL_COMPILE_STATUS, &ok);
            if (!ok) {
                char text[1024]{};
                glGetShaderInfoLog(shader, sizeof(text), nullptr, text);
                __android_log_print(ANDROID_LOG_ERROR, "QuestInsv", "VR180 shader: %s", text);
            }
            glAttachShader(built, shader);
            glDeleteShader(shader);
        }
        glLinkProgram(built);
        GLint linked = 0;
        glGetProgramiv(built, GL_LINK_STATUS, &linked);
        if (!linked) { glDeleteProgram(built); return 0; }
        return built;
    }
    bool ready() {
        if (program) return true;
        if (refused) return false;
        refused = true;
        client = reinterpret_cast<decltype(client)>(eglGetProcAddress("eglGetNativeClientBufferANDROID"));
        create = reinterpret_cast<decltype(create)>(eglGetProcAddress("eglCreateImageKHR"));
        destroy = reinterpret_cast<decltype(destroy)>(eglGetProcAddress("eglDestroyImageKHR"));
        target = reinterpret_cast<decltype(target)>(eglGetProcAddress("glEGLImageTargetTexture2DOES"));
        if (!client || !create || !destroy || !target) return false;
        program = build();
        if (!program) return false;
        auto at = [this](const char* name) { return glGetUniformLocation(program, name); };
        uniform.first = at("first"); uniform.second = at("second");
        uniform.turn = at("turn"); uniform.focal = at("focal"); uniform.centre = at("centre");
        uniform.area = at("area"); uniform.inside = at("inside"); uniform.k = at("k");
        uniform.bent = at("bent"); uniform.prism = at("prism"); uniform.xi = at("xi");
        uniform.angular = at("angular"); uniform.fifth = at("fifth"); uniform.flip = at("flip");
        uniform.net = at("net"); uniform.eye = at("eye");
        glGenTextures(2, textures);
        refused = false;
        return true;
    }
    static constexpr int kProbeWidth = 32, kProbeHeight = 16;
public:
    bool detect(const LensNumbers lens[2], const Vr180Source& first, const Vr180Source* second, bool* vr180) {
        return run(lens, first, second, 0, kProbeWidth, kProbeHeight, false, true, vr180);
    }
    // 两个缓冲区保持有效直至 GPU 读完；缺少第二目时绝不输出该帧。
    bool draw(const LensNumbers lens[2], const Vr180Source& first, const Vr180Source* second,
              GLuint framebuffer, int width, int height, bool flip) {
        return run(lens, first, second, framebuffer, width, height, flip, false, nullptr);
    }
private:
    static bool similar_eyes(const std::array<uint8_t, kProbeWidth * kProbeHeight * 4>& pixels) {
        double eye[2][kProbeHeight * kProbeWidth / 2]{};
        for (int n = 0; n < 2; ++n) for (int y = 0; y < kProbeHeight; ++y) for (int x = 0; x < kProbeWidth / 2; ++x) {
            const uint8_t* p = pixels.data() + (y * kProbeWidth + n * kProbeWidth / 2 + x) * 4;
            eye[n][y * kProbeWidth / 2 + x] = 0.2126 * p[0] + 0.7152 * p[1] + 0.0722 * p[2];
        }
        const int side = kProbeWidth / 2, count = side * kProbeHeight;
        for (int n = 0; n < 2; ++n) {
            double sum = 0, square = 0;
            for (double value : eye[n]) { sum += value; square += value * value; }
            if (square / count - (sum / count) * (sum / count) < 16.0) return false;
        }
        double best = -1;
        for (int shift = -4; shift <= 4; ++shift) {
            double a = 0, b = 0, aa = 0, bb = 0, ab = 0;
            int used = 0;
            for (int y = 0; y < kProbeHeight; ++y) for (int x = 0; x < side; ++x) {
                const int other = x + shift;
                if (other < 0 || other >= side) continue;
                const double u = eye[0][y * side + x], v = eye[1][y * side + other];
                a += u; b += v; aa += u * u; bb += v * v; ab += u * v; ++used;
            }
            const double left = aa - a * a / used, right = bb - b * b / used;
            if (left <= 0 || right <= 0) continue;
            best = std::max(best, (ab - a * b / used) / std::sqrt(left * right));
        }
        return best >= 0.80;
    }
    bool run(const LensNumbers lens[2], const Vr180Source& first, const Vr180Source* second,
             GLuint framebuffer, int width, int height, bool flip, bool probe, bool* vr180) {
        while (glGetError() != GL_NO_ERROR) {}
        if (!first.buffer || !second || !second->buffer || !ready()) return false;
        EGLImageKHR images[2] = {EGL_NO_IMAGE_KHR, EGL_NO_IMAGE_KHR};
        float area[4], inside[8], focal[4], centre[4], k[8], bent[8], prism[8], xi[2], angular[2], fifth[2], turn[18];
        bool ok = true;
        glUseProgram(program);
        GLuint probeFrame = 0, probeTexture = 0;
        if (probe) {
            glGenTextures(1, &probeTexture);
            glBindTexture(GL_TEXTURE_2D, probeTexture);
            glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA, kProbeWidth, kProbeHeight, 0, GL_RGBA, GL_UNSIGNED_BYTE, nullptr);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
            glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
            glGenFramebuffers(1, &probeFrame);
            glBindFramebuffer(GL_FRAMEBUFFER, probeFrame);
            glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, probeTexture, 0);
            const bool complete = glCheckFramebufferStatus(GL_FRAMEBUFFER) == GL_FRAMEBUFFER_COMPLETE;
            glBindTexture(GL_TEXTURE_2D, 0);
            if (!complete) {
                glDeleteFramebuffers(1, &probeFrame); glDeleteTextures(1, &probeTexture); glUseProgram(0);
                return false;
            }
            framebuffer = probeFrame;
        }
        const Vr180Source* sources[2] = {&first, second};
        for (int n = 0; n < 2; ++n) {
            const Vr180Source& source = *sources[n];
            AHardwareBuffer_Desc desc{};
            AHardwareBuffer_describe(source.buffer, &desc);
            area[n * 2] = desc.width ? static_cast<float>(source.width) / desc.width : 1;
            area[n * 2 + 1] = desc.height ? static_cast<float>(source.height) / desc.height : 1;
            const float x = 0.5f / std::max(source.width, 1), y = 0.5f / std::max(source.height, 1);
            const float limits[4] = {x, y, 1 - x, 1 - y};
            std::copy(limits, limits + 4, inside + n * 4);
            std::copy(lens[n].focal, lens[n].focal + 2, focal + n * 2);
            std::copy(lens[n].centre, lens[n].centre + 2, centre + n * 2);
            std::copy(lens[n].k, lens[n].k + 4, k + n * 4);
            if (probe) for (int r = 0; r < 9; ++r) turn[n * 9 + r] = r % 4 == 0 ? 1.0f : 0.0f;
            else std::copy(lens[n].turn, lens[n].turn + 9, turn + n * 9);
            std::copy(lens[n].bent, lens[n].bent + 4, bent + n * 4);
            std::copy(lens[n].prism, lens[n].prism + 4, prism + n * 4);
            xi[n] = lens[n].xi; angular[n] = lens[n].by_angle; fifth[n] = lens[n].fifth;
            glActiveTexture(GL_TEXTURE0 + n);
            const EGLint attributes[] = {EGL_IMAGE_PRESERVED_KHR, EGL_TRUE, EGL_NONE};
            images[n] = create(eglGetCurrentDisplay(), EGL_NO_CONTEXT, EGL_NATIVE_BUFFER_ANDROID, client(source.buffer), attributes);
            if (images[n] == EGL_NO_IMAGE_KHR) { ok = false; break; }
            glBindTexture(GL_TEXTURE_EXTERNAL_OES, textures[n]);
            target(GL_TEXTURE_EXTERNAL_OES, images[n]);
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MIN_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_MAG_FILTER, GL_LINEAR);
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
            glTexParameteri(GL_TEXTURE_EXTERNAL_OES, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
        }
        if (ok) {
            glUniform1i(uniform.first, 0); glUniform1i(uniform.second, 1);
            glUniformMatrix3fv(uniform.turn, 2, GL_TRUE, turn);
            glUniform2fv(uniform.focal, 2, focal); glUniform2fv(uniform.centre, 2, centre);
            glUniform2fv(uniform.area, 2, area); glUniform4fv(uniform.inside, 2, inside);
            glUniform4fv(uniform.k, 2, k); glUniform4fv(uniform.bent, 2, bent); glUniform4fv(uniform.prism, 2, prism);
            glUniform1fv(uniform.xi, 2, xi); glUniform1fv(uniform.angular, 2, angular); glUniform1fv(uniform.fifth, 2, fifth);
            glUniform1i(uniform.flip, flip);
            glBindFramebuffer(GL_FRAMEBUFFER, framebuffer);
            glViewport(0, 0, width, height);
            glDisable(GL_BLEND); glDisable(GL_DEPTH_TEST); glDisable(GL_CULL_FACE); glDisable(GL_SCISSOR_TEST);
            // 保持原有网格与投影，仅避免分段 flush 打断移动 GPU 的批次与 tiler。
            constexpr int kAcross = 256, kDown = 128;
            glUniform3i(uniform.net, kAcross, kDown, 0);
            for (int eye = 0; eye < 2; ++eye) {
                glUniform1i(uniform.eye, eye);
                glDrawArraysInstanced(GL_TRIANGLE_STRIP, 0, 2 * (kAcross + 1), kDown);
            }
        }
        // 调用方会在返回后释放或复用解码图像；引入跨帧 fence 持有前仍需在此等待 GPU。
        glFinish();
        if (probe && ok) {
            std::array<uint8_t, kProbeWidth * kProbeHeight * 4> pixels{};
            glReadPixels(0, 0, kProbeWidth, kProbeHeight, GL_RGBA, GL_UNSIGNED_BYTE, pixels.data());
            *vr180 = similar_eyes(pixels);
        }
        if (probeFrame) { glDeleteFramebuffers(1, &probeFrame); glDeleteTextures(1, &probeTexture); }
        for (int n = 1; n >= 0; --n) {
            glActiveTexture(GL_TEXTURE0 + n);
            glBindTexture(GL_TEXTURE_EXTERNAL_OES, 0);
            if (images[n] != EGL_NO_IMAGE_KHR) destroy(eglGetCurrentDisplay(), images[n]);
        }
        glUseProgram(0);
        glActiveTexture(GL_TEXTURE0);
        return glGetError() == GL_NO_ERROR && ok;
    }
public:
    void release() {
        if (program) { glDeleteProgram(program); glDeleteTextures(2, textures); }
        program = textures[0] = textures[1] = 0;
        refused = false;
    }
};
} // namespace quest::insv
