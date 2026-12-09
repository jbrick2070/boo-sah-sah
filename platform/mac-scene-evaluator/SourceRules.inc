// Generated from src/render/trilogy_renderer.cpp; run extract-source.py --write.
// Do not edit: the exact source method and pose body are compiled here.
namespace boo::scene::source {
struct DrawConstants { float rows[12]{}; };
struct Part { BmeshSubmesh sub{}; uint32_t kit=0; };
constexpr float kOrchidRoot[3]{0.03f,-2.68f,0.34f};
void composeAffine(const float* outer, const float* inner, float* result) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0]*inner[col] + a[1]*inner[4+col] + a[2]*inner[8+col];
        }
        result[4 * row + 3] += a[3];
    }
}

void poseOrchid(DrawConstants& draw, uint32_t part, float reveal, float time,
                float movement, float phase, float rotorWash = 0.f) noexcept {
    const float wind = terraceBreeze(time, phase); // the shared wind field (boo/wind_field.hpp)
    const float nod = std::sin(time*.62f+.65f+phase);
    const float origin[3]{};
    float stem[12];
    writeModelTransform(stem, origin, 0.f, movement*(.043f*nod-.13f*rotorWash),
                        movement*(.07f*wind+.28f*rotorWash), 1.f);
    for (int row=0; row<3; ++row) {
        const float* axis = stem+4*row;
        stem[4*row+3] = kOrchidRoot[row] -
            (axis[0]*kOrchidRoot[0] + axis[1]*kOrchidRoot[1] + axis[2]*kOrchidRoot[2]);
    }
    float rooted[12];
    composeAffine(draw.rows, stem, rooted);
    if (part < 10 || part > 16) {
        std::copy_n(rooted, 12, draw.rows);
        return;
    }
    // These parts were sculpted around the flower's throat. Opposite
    // wings cup toward the viewer together, with a small offset in timing.
    float pitch = 0.f, yaw = 0.f, roll = 0.f;
    if (part <= 14) {
        const float wingPhase = float(part-10)*.58f + phase;
        const float wave = std::sin(time*.97f+wingPhase) + .28f*std::sin(time*1.61f+wingPhase);
        const float side = (part==11 || part==13) ? -1.f : 1.f;
        yaw = part==10 ? 0.f : side*.13f*wave*movement;
        pitch = (part==10 ? .09f : .036f)*wave*movement;
        roll = part>=13 ? side*.065f*wave*movement : 0.f;
    }
    float blade[12];
    writeModelTransform(blade, origin, yaw, pitch, roll, .35f+.65f*reveal);
    composeAffine(rooted, blade, draw.rows);
}

struct Selector {
    ShowVisualMode visualMode=ShowVisualMode::FullFilm360s;
    bool isPartActiveInShow(const Part& p,float time) const noexcept {
        const uint32_t pt=p.sub.part;
        const bool hero=p.kit>=4;
        // "Last Light" keeps the dusk sky clean: the blimp joins the city after the opening's 45 s cut.
        if (p.kit==2 && pt==kSkyBlimp && visualMode==ShowVisualMode::FullFilm360s && time<float(kLastLightEnd)) return false;
        // Its banner stands on the terrace only in the full film's opening.
        if (p.kit==2 && (pt==kBannerMast || pt==kBannerCloth))
            return visualMode==ShowVisualMode::FullFilm360s && time<float(kLastLightEnd);
        if (p.kit==2 && (pt==kSkyPlane || pt==kSkyDrone || pt==kSkyBlimp || (pt>=kParcelCase && pt<=kParcelDock)) &&
            visualMode==ShowVisualMode::FullFilm360s && time>=335.5f) return false;
        if(visualMode==ShowVisualMode::SoloRT) {
            return p.kit==2||p.kit==3||(hero&&pt>=200&&pt<=215);
        }
        if(visualMode==ShowVisualMode::SoloTensor) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=219);
        }
        if(visualMode==ShowVisualMode::SoloNPU) {
            return p.kit==2||p.kit==3||(hero&&((pt>=210&&pt<=215)||(pt>=220&&pt<=227)));
        }
        if(visualMode==ShowVisualMode::SoloCUDA) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215);
        }
        // FullFilm360s 7-act activation
        if(time<45.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215&&time>=30.5f);
        }
        if(time<100.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=200&&pt<=215);
        }
        if(time<150.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=219);
        }
        if(time<195.f) {
            return p.kit==2||p.kit==3||(hero&&((pt>=210&&pt<=215)||(pt>=220&&pt<=227)));
        }
        if(time<245.f) {
            return p.kit==2||p.kit==3||(hero&&pt>=210&&pt<=215);
        }
        if(time<275.f) {
            return p.kit==1; // Act 5 Signal Hijack over Shenzhen Bay eVTOL
        }
        if(time<338.5f) {
            return p.kit==2||p.kit==3||(hero&&((pt>=200&&pt<=207)||(pt>=210&&pt<=227)||(time>=335.5f&&pt>=230&&pt<=249)));
        }
        // Dawn Bathroom / Alcove finale: show distant Taipei 101, Xinyi skyline & Taipei Basin ground/ridges (excluding street trees & rooftop altar)
        if(p.kit==2) return pt==0u||pt==3u||pt==4u||pt==6u||pt==kTaipeiDamperPart;
        return p.kit==3||(hero&&((pt>=210&&pt<=215&&time<341.8f)||(pt>=230&&pt<=249)));
    }
};
}
