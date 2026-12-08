#include "../mac-particle-probe/particles.metal"
// Raster path translated from VSLiveParticles/PSLiveParticles. Rotor wash is
// not yet included; its interval is deliberately excluded by the host.
struct ParticleScene { float4 eyeFov, rightAspect, upTime, forwardReveal; uint4 dimensionsFlags; float4 pulse; };
#define gCamEye scene.eyeFov.xyz
#define gFovY scene.eyeFov.w
#define gCamRight scene.rightAspect.xyz
#define gAspect scene.rightAspect.w
#define gCamUp scene.upTime.xyz
#define gFilmTime scene.upTime.w
#define gCamForward scene.forwardReveal.xyz
#define gRevealOpen01 scene.forwardReveal.w
#define gCanvasWidth scene.dimensionsFlags.x
#define gCanvasHeight scene.dimensionsFlags.y
#define gSceneFlags scene.dimensionsFlags.z
#define gEmissivePulse scene.pulse.x
struct VSParticleOut { float4 position [[position]]; float2 quadUv; float4 colorAndKind; float rayDist; float energyScale; };
float3 safeNormalize(float3 v) { return v*rsqrt(max(dot(v,v),1e-12f)); }
float3 evalThinFilmInterference(float cosTheta,float thicknessMicrons) {
    float3 wavelength=float3(.645f,.530f,.460f); float3 ior=1.50f+.0055f/(wavelength*wavelength);
    float scale=4.0f*M_PI_F*thicknessMicrons*max(cosTheta,.06f);
    return .5f+.5f*cos(scale*ior/wavelength+float3(0,.35f,.70f));
}
VSParticleOut filmParticleVertexCore(uint vertId,uint instId,const device Particle* gInParticles,constant ParticleScene& scene)
{
    VSParticleOut vout;
    vout.position     = float4(0.0, 0.0, 0.0, 0.0);
    vout.quadUv       = float2(0.0, 0.0);
    vout.colorAndKind = float4(0.0, 0.0, 0.0, 0.0);
    vout.rayDist      = 0.0;
    vout.energyScale  = 0.0;

    Particle p = gInParticles[instId];
    float3 center = p.positionAge.xyz;
    float age01   = p.positionAge.w;
    float3 vel    = p.velocityKind.xyz;
    float kind    = p.velocityKind.w;

    bool isMote = (kind >= 0.5);
    bool isM2 = (gSceneFlags & 2u) != 0u;
    bool isMutiny = (gSceneFlags & 16u) != 0u;
    bool isShow3D = (gSceneFlags & 32u) != 0u;
    uint detail = (gSceneFlags >> 8u) & 3u;
    bool isSubstitute = (gSceneFlags & 1024u) != 0u;
    // Keep the full simulation workload, but draw a stable sparse subset so
    // the velocity field frames the hero instead of veiling its silhouette.
    if (isMutiny && !isSubstitute) {
        uint stride = (detail == 0u) ? 9u : ((detail == 1u) ? 5u : 2u);
        if (((instId ^ (instId >> 3u)) % stride) != 0u) return vout;
    }
    if(isM2) {
        uint act=(gSceneFlags>>2u)&3u;
        if(act==0u) {
            // Restrained directional river-crossing rain: sparse enough to keep bridge rivets, rails & skyline sharp
            if(isMote || (instId%3u)!=0u) return vout;
            center.z+=gCamEye.z+3.2;
            center.x*=1.35;
        }
        if(act==2u) {
            if(!isMote && (instId%6u)!=0u) return vout;
            if(isMote) {
                if((instId%6u)!=0u) return vout;
                // Gentle sanctuary mist motes drifting broadly across the reflecting pool & plinth (never clumping behind the stem)
                center = float3(0.0, 3.45, 5.35) + (center - float3(0.0, 7.5, 5.5)) * float3(0.56, 0.14, 0.42);
            }
        }
    }
    else if (isShow3D)
    {
        if (gFilmTime >= 338.0)
        {
            // Enclosed Dawn Bathroom Finale: ZERO indoor rain; ultra-subtle warm dust motes in window sunbeams
            if (!isMote || (instId % 20u) != 0u) return vout;
            float h1 = fract((float)instId * 0.6180339);
            float h2 = fract((float)instId * 0.3819660);
            float h3 = fract((float)instId * 0.7548776);
            float driftT = gFilmTime * 0.08 + h1 * 6.2831853;
            center = float3(
                mix(-0.32, 1.42, h1) + 0.06 * sin(driftT),
                mix(3.62, 5.02, h2) + 0.05 * cos(driftT * 0.85 + h3 * 4.0),
                mix(4.55, 6.28, h3) + 0.05 * sin(driftT * 0.72));
        }
        else
        {
            if (!isMote && (instId % 6u) != 0u) return vout;
            if (isMote)
            {
                if ((instId % 6u) != 0u) return vout;
                center = float3(0.0, 3.45, 5.35) + (center - float3(0.0, 7.5, 5.5)) * float3(0.56, 0.14, 0.42);
            }
        }
    }
    float3 relCenter = center - gCamEye;
    float zCenter = dot(relCenter, gCamForward);
    // The distant rooftop view needs a longer range for the substitute. The
    // pixel shader still rejects particles occluded by the scene distance buffer.
    float farCull = (isMutiny && isSubstitute) ? 256.0f : 52.0f;
    if (zCenter <= 0.18f || zCenter >= farCull)
        return vout;

    const float2 kCorners[6] = {
        float2(-1.0, -1.0), float2( 1.0, -1.0), float2(-1.0,  1.0),
        float2(-1.0,  1.0), float2( 1.0, -1.0), float2( 1.0,  1.0)
    };
    float2 corner = kCorners[vertId % 6u];

    float moteGate = smoothstep(0.12, 0.72, gRevealOpen01);
    if (isMote && moteGate <= 0.002)
        return vout;

    bool isMidnight = (gSceneFlags & 1u) != 0u;
    float tanHalfFov = tan(gFovY * 0.5);
    float pixelWorldSize = zCenter * tanHalfFov * (2.0 / max((float)gCanvasHeight, 1.0));

    float3 viewDir = safeNormalize(relCenter);
    float3 axisLong;
    float3 axisWide;
    float halfLen;
    float halfWid;
    float energy = isM2
        ? (.32 * smoothstep(0, 2, min(abs(gFilmTime - 60), abs(gFilmTime - 120))))
        : (isMutiny ? 0.36 : (isShow3D ? 0.34 : 1.0));

    // Keep the two CUDA strands' dyes attached to their particles as the
    // formation changes. The lower-density substitute uses the same palette.
    float grain = fract(float(instId & 255u) * 0.6180339);
    bool tracer = false;
    if (isMutiny)
    {
        energy *= mix(.48, detail > 0u ? .95 : .72, grain);
        // Far subpixel motes need more energy at substitute densities.
        if (isSubstitute) energy *= 3.0f;
        tracer = isMote && detail > 0u && (instId & 3u) == 1u;
    }

    if (!isMote || tracer)
    {
        float3 velProj = vel - viewDir * dot(vel, viewDir);
        float velMag = length(velProj);
        axisLong = (velMag > 1e-3) ? (velProj / velMag) : gCamUp;
        axisWide = safeNormalize(cross(viewDir, axisLong));

        float desiredWid = (isM2 || isShow3D) ? 0.0042 : (isMutiny ? 0.0038 : 0.0055);
        halfWid = max(desiredWid, pixelWorldSize * 0.75);
        energy *= saturate(desiredWid / max(halfWid, 1e-4));
        halfLen = clamp(length(vel) * ((isM2 || isShow3D) ? 0.010 : 0.013), halfWid * 3.0, (isM2 || isShow3D) ? 0.14 : (isMutiny ? 0.11 : 0.19));
        if (tracer)
            halfLen = max(halfWid * 2.8, min(0.095, 0.033 * velMag));
    }
    else
    {
        float spin = (float)(instId & 255u) * 0.17 + gFilmTime * 0.65;
        float cs = cos(spin);
        float sn = sin(spin);
        axisWide = gCamRight * cs + gCamUp * sn;
        axisLong = -gCamRight * sn + gCamUp * cs;

        bool isDawnMote = isShow3D && (gFilmTime >= 338.0);
        float radScale = isDawnMote ? 0.18 : ((isM2 || isShow3D) ? 0.48 : (isMutiny ? 0.54 : 1.0));
        float desiredRad = (0.0085 + 0.0070 * fract((float)instId * 0.371)) * radScale;
        halfWid = max(desiredRad, pixelWorldSize * ((isM2 || isShow3D || isMutiny) ? 0.78 : 1.05));
        halfLen = halfWid;
        energy *= saturate(desiredRad / max(halfWid, 1e-4)) * ((isDawnMote ? 0.16 : ((isM2 || isShow3D) ? 0.42 : (isMutiny ? 0.52 : 0.55))) * moteGate);
    }

    // Smooth lifecycle fade at birth & death so looping/respawning particles never pop
    float lifeFade = smoothstep(0.0, 0.12, age01) * (1.0 - smoothstep(0.82, 1.0, age01));
    float3 worldCorner = center + axisWide * (corner.x * halfWid) + axisLong * (corner.y * halfLen);
    float3 rel = worldCorner - gCamEye;
    float zCam = max(dot(rel, gCamForward), 0.05);
    float xCam = dot(rel, gCamRight);
    float yCam = dot(rel, gCamUp);

    float ndcX = xCam / (zCam * gAspect * tanHalfFov);
    float ndcY = yCam / (zCam * tanHalfFov);

    float3 colJade   = float3(0.06, 0.90, 0.76);
    float3 colOrchid = isMidnight ? float3(0.95, 0.20, 0.78) : float3(0.88, 0.26, 0.92);
    float3 colAmber  = float3(1.00, 0.66, 0.18);

    float3 tint;
    if (!isMote)
    {
        if (isM2 || isShow3D)
        {
            tint = float3(0.20, 0.28, 0.36) * (0.20 + 0.12 * kind);
        }
        else if (isMutiny)
        {
            tint = mix(colJade, colAmber, 0.35 + 0.35 * sin(center.y * 0.8 + gFilmTime)) * 0.38;
        }
        else
        {
            // Rain filaments catch Taipei colonnade neon (x = +-3.92) and sanctuary vault glow
            float neonPhase = 0.5 + 0.5 * sin(center.z * 0.55 - gFilmTime * 0.75);
            float3 neonTint = mix(colJade, mix(colAmber, colOrchid, 0.4), neonPhase);
            float nearSign = 1.0 / (1.0 + 0.25 * pow(abs(abs(center.x) - 3.92), 2.0));
            tint = mix(float3(0.16, 0.40, 0.58), neonTint, saturate(0.32 + 0.68 * nearSign)) * (0.16 + 0.14 * kind);
        }
    }
    else
    {
        // Faceted sanctuary pollen & crystal motes
        float hPick = fract((float)instId * 0.6180339);
        float3 baseHue = (isM2 || isShow3D)
            ? ((hPick < 0.48) ? float3(0.92, 0.68, 0.28) : ((hPick < 0.82) ? float3(0.55, 0.84, 0.78) : float3(0.85, 0.78, 0.82)))
            : (isMutiny
                ? ((hPick < 0.52) ? colJade : ((hPick < 0.82) ? colAmber : colOrchid))
                : ((hPick < 0.36) ? colAmber : ((hPick < 0.70) ? colJade : colOrchid)));
        tint = baseHue * (0.62 + 0.75 * gRevealOpen01) * (1.0 + gEmissivePulse * 0.45);
    }

    if (isMutiny)
    {
        float3 cool = mix(float3(0.035, 0.54, 0.70), float3(0.33, 1.00, 0.78), grain);
        float3 warm = isMidnight ? float3(0.96, 0.25, 0.67) : float3(1.00, 0.56, 0.18);
        tint = ((instId & 4u) != 0u ? warm : cool) * (0.62 + 0.25 * gEmissivePulse);
    }
    vout.position     = float4(ndcX * zCam, ndcY * zCam, 0.5 * zCam, zCam);
    vout.quadUv       = corner;
    vout.colorAndKind = float4(tint, (isMote && !tracer) ? 1.0 : 0.0);
    vout.rayDist      = length(relCenter);
    vout.energyScale  = energy * lifeFade;
    return vout;
}
vertex VSParticleOut filmParticleVertex(uint vertId [[vertex_id]],uint instId [[instance_id]],
    const device Particle* particles [[buffer(0)]],constant ParticleScene& scene [[buffer(1)]]) {
    return filmParticleVertexCore(vertId,instId,particles,scene);
}
kernel void filmParticleVertexReference(const device Particle* particles [[buffer(0)]],constant ParticleScene& scene [[buffer(1)]],
                                         device float4* out [[buffer(2)]],uint id [[thread_position_in_grid]]) {
    if(id!=0) return;
    VSParticleOut v=filmParticleVertexCore(0,0,particles,scene);
    out[0]=v.position;out[1]=float4(v.quadUv,v.rayDist,v.energyScale);out[2]=v.colorAndKind;
}
float3 filmParticleProfile(float2 q,float4 colorAndKind) {
    float3 hdr = float3(0.0);

    if (colorAndKind.w > 1.5)
    {
        hdr = colorAndKind.rgb * exp(-3.8 * q.x * q.x);
    }
    else if (colorAndKind.w < 0.5)
    {
        // Cylindrical refractive rain filament profile with crisp specular spine
        float radial = abs(q.x);
        float axial  = abs(q.y);
        if (radial > 1.0 || axial > 1.0)
            return float3(0.0);
        float coreSpine = exp(-7.5 * radial * radial) * (1.0 - axial * axial);
        float edgeGlint = exp(-22.0 * pow(abs(radial - 0.52), 2.0)) * (1.0 - axial);
        hdr = colorAndKind.rgb * (coreSpine * 0.85 + edgeGlint * 0.45);
    }
    else
    {
        // Mathematically shaded 3D octahedral micro-crystalote (`|x| + |y| <= 1` diamond silhouette + 3D facet normal!)
        float l1 = abs(q.x) + abs(q.y);
        if (l1 > 1.0)
            return float3(0.0);
        float nz = max(1.0 - l1, 0.0);
        float3 facetN = safeNormalize(float3(q.x * 1.35, q.y * 1.35, nz + 0.25));
        float3 lightDir = safeNormalize(float3(-0.35, 0.75, 0.56));
        float facetSpec = pow(saturate(dot(facetN, lightDir)), 18.0);
        float3 thinFilm = evalThinFilmInterference(saturate(facetN.z), 0.38 + 0.14 * q.x);
        float jewelCore = exp(-4.8 * dot(q, q));
        hdr = colorAndKind.rgb * mix(float3(1.0, 1.0, 1.0), thinFilm * 1.3, 0.55) * (jewelCore * 0.90 + (1.0 - l1) * 0.35)
            + float3(1.0, 0.92, 0.78) * facetSpec * 0.55;
    }

    return hdr;
}
float filmParticleSoftOcclusion(float sceneDistance,float particleDistance) {
    return saturate((sceneDistance-particleDistance+.06f)*4.0f);
}
fragment float4 filmParticleFragment(VSParticleOut pin [[stage_in]],constant ParticleScene& scene [[buffer(1)]],texture2d<float,access::read> gSceneDepthTex [[texture(0)]]) {
    int2 pix=clamp(int2(pin.position.xy),int2(0),int2(int(gCanvasWidth)-1,int(gCanvasHeight)-1));
    float soft=filmParticleSoftOcclusion(gSceneDepthTex.read(uint2(pix)).r,pin.rayDist);
    float2 q=pin.quadUv;
    if(soft<=.001f || (pin.colorAndKind.w<.5f && (abs(q.x)>1 || abs(q.y)>1)) ||
       (pin.colorAndKind.w>=.5f && pin.colorAndKind.w<=1.5f && abs(q.x)+abs(q.y)>1)) discard_fragment();
    return float4(filmParticleProfile(q,pin.colorAndKind)*(pin.energyScale*soft),0);
}
kernel void filmParticleProfileReference(device float4* out [[buffer(0)]],uint id [[thread_position_in_grid]]) {
    if(id==0) out[0]=float4(filmParticleProfile(float2(.2f,.3f),float4(.2f,.4f,.6f,0)),1);
    if(id==1) out[1]=float4(filmParticleProfile(float2(.2f,-.3f),float4(.2f,.4f,.6f,1)),1);
    if(id==2) out[2]=float4(filmParticleSoftOcclusion(10.1f,10.f),filmParticleSoftOcclusion(9.f,10.f),filmParticleSoftOcclusion(11.f,10.f),1);
}
