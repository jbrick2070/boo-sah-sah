// Generated from src/render/trilogy_renderer.cpp by extract.py.
void composeAffine(const float* outer, const float* inner, float* result) noexcept {
    for (int row = 0; row < 3; ++row) {
        const float* a = outer + 4 * row;
        for (int col = 0; col < 4; ++col) {
            result[4 * row + col] = a[0]*inner[col] + a[1]*inner[4+col] + a[2]*inner[8+col];
        }
        result[4 * row + 3] += a[3];
    }
}
float cityFlightMotion(const FrameContext& f) {
    return boo::cityFlightMotion(f.reducedFlash, f.motionScale);
}

struct Part {BmeshSubmesh sub;uint32_t kit;};
struct DrawConstants {float rows[12]{};};
struct Pose {
    static constexpr auto visualMode=ShowVisualMode::FullFilm360s;
    DrawConstants transform(const Part& p,const FrameContext& f,float time,bool oppositeAirliner=false) {
        DrawConstants dc{};float scale=1,x=0,y=0,z=0,yaw=0,pitch=0,roll=0;
        auto smoother=[](float v){v=std::clamp(v,0.f,1.f);return v*v*v*(v*(v*6.f-15.f)+10.f);};
        const bool police = p.kit==0 && p.sub.part>=kShanghaiPoliceCabin && p.sub.part<=kShanghaiPoliceFan;
        if (police) {
            // Follow the open water beyond the bridge. The level, broadside
            // section reads against the sky after the egrets clear the span.
            const auto helicopter=shanghaiPolicePose(time,cityFlightMotion(f));
            x=helicopter.center[0]; y=helicopter.center[1]; z=helicopter.center[2];
            yaw=helicopter.yaw; roll=helicopter.bank;
        }
        if(p.kit==2) {
            scale=.080f;x=18.5f;z=60.0f;
            if(visualMode==ShowVisualMode::FullFilm360s&&time>=335.5f) {
                // Elevate Dawn Bathroom to 18th-floor Taipei penthouse: frame bamboo modules, 88F golden TMD & 508m spire cleanly in picture window
                const float care=smoother((time-335.5f)/6.0f);
                scale=.080f-.016f*care;
                x=18.5f+14.5f*care;
                y=-9.6f*care;
                z=60.0f+6.0f*care;
            }
        }
        if(p.sub.part==kSkyDrone && p.kit==2) {
            const float motion=cityFlightMotion(f);
            const auto pos=sanctuaryCourierPosition(time,motion,&yaw);
            x=pos[0]; y=pos[1]; z=pos[2]; scale=.61f;
            roll=.10f*motion;
        }
        if (p.kit==1 && p.sub.part>=kShenzhenRelay && p.sub.part<=kShenzhenRelayHose) {
            const float localTime=visualMode==ShowVisualMode::FullFilm360s ? (time-245.f)*2.f : time-60.f;
            const auto relay=relayFlyby(localTime,cityFlightMotion(f));
            x=relay.center[0]; y=relay.center[1]; z=relay.center[2];
            yaw=relay.yaw; pitch=relay.pitch; roll=relay.bank; scale=1.8f;
        }
        if(p.sub.part==kSkyBlimp && p.kit==2) {
            const float crossing=visualMode==ShowVisualMode::M2Trilogy180s ? 148.f : 13.f;
            const float phase=(time-crossing)*.019f*cityFlightMotion(f);
            const float sn=std::sin(phase), cs=std::cos(phase);
            x=26.f+30.f*sn; y=32.f+.50f*sn; z=104.f+12.f*(1.f-cs);
            // The nose points along local +X. Keep its heading tangent to the circuit.
            yaw=-std::atan2(12.f*sn,30.f*cs);
            scale=1.f;
        }
        if(p.sub.part==kSkyPlane && p.kit<3) {
            // A shallow circuit above the skyline. Using a closed path keeps
            // distant traffic continuous under scrubs and long Explore sessions.
            const bool trilogy=visualMode==ShowVisualMode::M2Trilogy180s;
            const float crossing=p.kit==2?(trilogy?148.f:13.f):(p.kit==1?(trilogy?84.f:257.f):40.f);
            const float motion=cityFlightMotion(f);
            if(oppositeAirliner) {
                // The return flight runs farther north and below the first.
                const float a=(time-crossing-4.f)*.026f*motion;
                x=-21.f-111.f*std::sin(a); z=162.f-20.f*std::cos(a);
                y=38.f+1.6f*std::sin(a);
                yaw=std::atan2(-111.f*std::cos(a),20.f*std::sin(a));
                roll=-.07f*motion;scale=.76f;
            } else {
                const float a=(time-crossing)*.031f*motion;
                x=7.f+125.f*std::sin(a); z=119.f-29.f*std::cos(a);
                y=(p.kit==2?41.f:(p.kit==1?26.f:29.f))+2.f*std::sin(a);
                yaw=std::atan2(125.f*std::cos(a),29.f*std::sin(a));
                roll=.085f*motion;scale=.90f;
            }
        }
        if (p.kit==2 && (p.sub.part==kObservatoryLiftShaft || p.sub.part==kObservatoryLiftCab)) {
            // Inside the tower's south glazing, west of the suspended damper.
            const float local=visualMode==ShowVisualMode::M2Trilogy180s ? time-120.f : time;
            const float lift=p.sub.part==kObservatoryLiftCab ? cityLiftTravel(true,local,cityFlightMotion(f)) : 0.f;
            x+=-10.9f*scale;
            y+=(396.5f+lift)*scale;
            z+=-11.6f*scale;
        }
        if (p.kit==1 && (p.sub.part==kWaterfrontLiftRails || p.sub.part==kWaterfrontLiftCab)) {
            // The twin tech towers address the bay. The cab runs up the south
            // face of the east tower, aligned to its existing 0.05 radian skew.
            const float local=visualMode==ShowVisualMode::FullFilm360s ? time-245.f : time-60.f;
            const float lift=p.sub.part==kWaterfrontLiftCab ? cityLiftTravel(false,local,cityFlightMotion(f)) : 0.f;
            scale=.80f;
            x=-7.28f; y=-.44f+lift*scale; z=57.45f; yaw=-.05f;
        }
        const float position[3] = {x, y, z};
        float rows[12];
        writeModelTransform(rows, position, yaw, pitch, roll, scale);
        std::copy_n(rows,12,dc.rows);
        if (police && p.sub.part!=kShanghaiPoliceCabin) {
            const bool mainRotor=p.sub.part==kShanghaiPoliceRotor;
            const auto& hub=mainRotor ? kShanghaiMainHub : kShanghaiTailHub;
            const float spin=(mainRotor ? 12.7f : -19.1f)*time*cityFlightMotion(f);
            float local[12];
            writeModelTransform(local,hub.data(),mainRotor ? spin : 0.f,mainRotor ? 0.f : spin,0.f,1.f);
            composeAffine(rows,local,dc.rows);
        }
        return dc;
    }
};
