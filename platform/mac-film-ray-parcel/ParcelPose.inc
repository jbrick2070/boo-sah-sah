// Generated unchanged source branches from src/render/trilogy_renderer.cpp.
inline float cityFlightMotion(const FrameContext& f) {
    return boo::cityFlightMotion(f.reducedFlash, f.motionScale);
}

struct ParcelPart { boo::BmeshSubmesh sub; uint32_t kit; };
struct ParcelDraw { float rows[12]{}; };
struct ParcelPoseSource {
    const boo::BakedPhysics& physics;
    const boo::BakedPhysics& filmBakedPhysics() const { return physics; }
    ParcelDraw transform(const ParcelPart& p,const boo::FrameContext& f,float time) const {
#if defined(__clang__)
#pragma clang fp contract(off)
#endif
        ParcelDraw dc{};float scale=1,x=0,y=0,z=0,yaw=0,pitch=0,roll=0,lineLength=1;
        if(p.kit==2 && p.sub.part==kParcelDock) {
            x=kParcelDockPosition[0]; y=kParcelDockPosition[1]; z=kParcelDockPosition[2]; scale=1.f;
        } else if(p.kit==2 && (p.sub.part==kParcelCase || p.sub.part==kParcelLine)) {
            const auto parcel=sanctuaryParcelPose(time,cityFlightMotion(f));
            const bool line=p.sub.part==kParcelLine;
            const auto& position=line ? parcel.lineOrigin : parcel.center;
            x=position[0]; y=position[1]; z=position[2];
            yaw=line ? 0.f : parcel.yaw;
            scale=1.f;
            if(line) lineLength=parcel.lineLength;
        }
        const float position[3] = {x, y, z};
        float rows[12];
        writeModelTransform(rows, position, yaw, pitch, roll, scale);
        rows[5]*=lineLength; // A vertical winch line has identity rotation.
        std::copy_n(rows,12,dc.rows);
        if(p.kit==2 && (p.sub.part==kParcelCase || p.sub.part==kParcelLine)) {
            // Baked PhysX swing (assets/physics/parcel_winch.bphys), scaled by the motion setting about the
            // authored pose: a pure function of film time, so seeking and replays are exact.
            if (const BakedTrack* track=filmBakedPhysics().find("parcel_case"); track && track->covers(time)) {
                const float motion=cityFlightMotion(f);
                const auto rest=sanctuaryParcelPose(time,motion);
                const auto rest1=sanctuaryParcelPose(time,1.f);
                const BakedPose baked=track->sample(time);
                auto mul=[](const float a[4],const float b[4],float out[4]) {
                    out[0]=a[3]*b[0]+a[0]*b[3]+a[1]*b[2]-a[2]*b[1];
                    out[1]=a[3]*b[1]-a[0]*b[2]+a[1]*b[3]+a[2]*b[0];
                    out[2]=a[3]*b[2]+a[0]*b[1]-a[1]*b[0]+a[2]*b[3];
                    out[3]=a[3]*b[3]-a[0]*b[0]-a[1]*b[1]-a[2]*b[2];
                };
                const float yawInv[4]={0.f,-std::sin(.5f*rest1.yaw),0.f,std::cos(.5f*rest1.yaw)};
                const float yawNow[4]={0.f,std::sin(.5f*rest.yaw),0.f,std::cos(.5f*rest.yaw)};
                float swing[4]; mul(baked.rotation.data(),yawInv,swing);           // the sway alone
                if (swing[3]<0.f) for (float& c : swing) c=-c;
                float scaled[4]; float n=0.f;
                for (int k=0;k<4;++k) { scaled[k]=(k==3?1.f:0.f)*(1.f-motion)+swing[k]*motion; n+=scaled[k]*scaled[k]; }
                n=std::sqrt(std::max(n,1e-12f));
                for (float& c : scaled) c/=n;
                float q[4]; mul(scaled,yawNow,q);
                const float centre[3]={rest.center[0]+motion*(baked.position[0]-rest1.center[0]),
                                       rest.center[1]+motion*(baked.position[1]-rest1.center[1]),
                                       rest.center[2]+motion*(baked.position[2]-rest1.center[2])};
                const float qx=q[0],qy=q[1],qz=q[2],qw=q[3];
                const float r[9]={1.f-2.f*(qy*qy+qz*qz),2.f*(qx*qy-qz*qw),2.f*(qx*qz+qy*qw),
                                  2.f*(qx*qy+qz*qw),1.f-2.f*(qx*qx+qz*qz),2.f*(qy*qz-qx*qw),
                                  2.f*(qx*qz-qy*qw),2.f*(qy*qz+qx*qw),1.f-2.f*(qx*qx+qy*qy)};
                if (p.sub.part==kParcelCase) {
                    for (int row=0;row<3;++row) {
                        dc.rows[row*4]=r[row*3]; dc.rows[row*4+1]=r[row*3+1]; dc.rows[row*4+2]=r[row*3+2]; dc.rows[row*4+3]=centre[row];
                    }
                } else {
                    // The line runs from the drone's belly to the case latch, 0.26 m above the case centre.
                    const float latch[3]={centre[0]+r[1]*.26f,centre[1]+r[4]*.26f,centre[2]+r[7]*.26f};
                    const float d[3]={latch[0]-rest.lineOrigin[0],latch[1]-rest.lineOrigin[1],latch[2]-rest.lineOrigin[2]};
                    const float length=std::max(.018f,std::sqrt(d[0]*d[0]+d[1]*d[1]+d[2]*d[2]));
                    // Model -Y (0 .. -1) maps onto d: the line's Y axis is -d/|d|, scaled by its length.
                    const float yAxis[3]={-d[0]/length,-d[1]/length,-d[2]/length};
                    const float ref[3]={std::abs(yAxis[2])<.9f?0.f:1.f,0.f,std::abs(yAxis[2])<.9f?1.f:0.f};
                    float xAxis[3]={yAxis[1]*ref[2]-yAxis[2]*ref[1],yAxis[2]*ref[0]-yAxis[0]*ref[2],yAxis[0]*ref[1]-yAxis[1]*ref[0]};
                    const float xl=std::sqrt(xAxis[0]*xAxis[0]+xAxis[1]*xAxis[1]+xAxis[2]*xAxis[2]);
                    for (float& c : xAxis) c/=std::max(xl,1e-6f);
                    const float zAxis[3]={xAxis[1]*yAxis[2]-xAxis[2]*yAxis[1],xAxis[2]*yAxis[0]-xAxis[0]*yAxis[2],xAxis[0]*yAxis[1]-xAxis[1]*yAxis[0]};
                    for (int row=0;row<3;++row) {
                        dc.rows[row*4]=xAxis[row]; dc.rows[row*4+1]=yAxis[row]*length; dc.rows[row*4+2]=zAxis[row];
                        dc.rows[row*4+3]=rest.lineOrigin[row];
                    }
                }
            }
        }
        return dc;
    }
};
