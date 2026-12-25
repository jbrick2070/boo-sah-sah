#include "boo/frame_generation.hpp"
#include <algorithm>
#ifdef BOO_HAS_STREAMLINE
#include "boo/startup_progress.hpp"
#include "boo/m1_scene.hpp"
#include "boo/logging.hpp"
#include <windows.h>
#include <d3d12.h>
#include <DirectXMath.h>
#include <chrono>
#include <cmath>
#include <filesystem>
#include <cstring>
#include <sl.h>
#include <sl_dlss_g.h>
#include <sl_reflex.h>
#include <sl_pcl.h>
#include <sl_security.h>
#endif

namespace boo {
void FrameGenerationStats::setLatencySamples(LatencyWindow byFrameAge) noexcept {
    clearLatency();
    for (size_t age=0;age<byFrameAge.size();++age) {
        const double ms=byFrameAge[age];
        if (ms<=0) continue;
        if (!reflexSamples) {
            if (age>=8) return; // The entire window is stale.
            simToGpuMs=ms;
        }
        simToGpuAvgMs+=ms;
        byFrameAge[reflexSamples++]=ms;
    }
    if (!reflexSamples) return;
    simToGpuAvgMs/=reflexSamples;
    const auto p95=(95*reflexSamples+99)/100-1; // nearest rank
    std::nth_element(byFrameAge.begin(),byFrameAge.begin()+p95,byFrameAge.begin()+reflexSamples);
    simToGpuP95Ms=byFrameAge[p95];
}

struct FrameGeneration::Impl {
    FrameGenerationStats stats{};
    bool nativeRecoveryRequired=false;
#ifdef BOO_HAS_STREAMLINE
    HMODULE module=nullptr;
    bool initialized=false,fg=false,reflex=false,simOpen=false,renderOpen=false,tagged=false,history=false;
    bool sceneValid=false,dynamicSupported=false,optionDynamic=false;
    bool fgLoaded=false,pcl=false,pclConfigured=false,optionsConfigured=false,driverFlash=false;
    uint32_t optionFrames=0,frameIndex=0,minDimension=0,lastStatus=0;
    uint64_t latencyEpoch=1,lastReport=0;
    std::chrono::steady_clock::time_point reportTime{};
    sl::Result lastTagResult=sl::Result::eOk;
    FrameGenerationMode requested=FrameGenerationMode::Off;
    ReflexMode lastReflex=ReflexMode::Off;
    sl::FrameToken* token=nullptr;
    sl::ViewportHandle viewport{0};
    std::filesystem::path pluginFolder;
    PFun_slInit* init{};PFun_slShutdown* shutdown{};PFun_slSetD3DDevice* device{};
    PFun_slIsFeatureSupported* supports{};PFun_slUpgradeInterface* upgrade{};
    PFun_slGetFeatureFunction* featureFn{};PFun_slGetNewFrameToken* newToken{};
    PFun_slSetTagForFrame* setTag{};PFun_slSetConstants* constants{};
    PFun_slDLSSGSetOptions* fgOptions{};PFun_slDLSSGGetState* fgState{};
    PFun_slReflexSetOptions* reflexOptions{};PFun_slReflexGetState* reflexState{};
    PFun_slReflexSleep* sleep{};PFun_slPCLSetMarker* mark{};
    PFun_slPCLGetState* pclState{};PFun_slPCLSetOptions* pclOptions{};
    sl::Constants camera{};
    DirectX::XMFLOAT4X4 previousViewProjection{};
    ID3D12Resource* depth=nullptr;ID3D12Resource* motion=nullptr;
    uint32_t inputW=0,inputH=0;
    std::chrono::steady_clock::time_point sampled{};
    uint32_t baseSamples=0,displaySamples=0;
    void clearPresentationMeasurements() {
        stats.generatedPerFrame=0;
        stats.framesActuallyPresented=0;
        stats.displayedFps=0;
        stats.renderedFps=0;
        sampled={};
        baseSamples=displaySamples=0;
    }
    void clearLatency() {
        stats.clearLatency();
        lastReport=0;
        latencyEpoch=uint64_t(frameIndex)+1;
        reportTime={};
    }
    void forgetFrameGeneration() {
        fg=history=tagged=sceneValid=false;
        stats.state=RendererFeatureState::Unavailable;
        stats.maxGeneratedPerFrame=0;
        clearPresentationMeasurements();
    }
    bool setFrames(uint32_t n,bool dynamic=false) {
        if (!fg || !fgOptions) return false;
        if (n==optionFrames && dynamic==optionDynamic) return true;
        sl::DLSSGOptions options{};
        options.mode=dynamic ? sl::DLSSGMode::eDynamic : n ? sl::DLSSGMode::eOn : sl::DLSSGMode::eOff;
        options.numFramesToGenerate=std::max(1u,n);
        options.enableUserInterfaceRecomposition=sl::Boolean::eTrue;
        if (fgOptions(viewport,options)!=sl::Result::eOk) {
            bool stopped=false;
            if (n) {
                options.mode=sl::DLSSGMode::eOff;
                options.numFramesToGenerate=1;
                stopped=fgOptions(viewport,options)==sl::Result::eOk;
            }
            if (!stopped) {
                // Dropping our tags cannot turn off a live swapchain proxy.
                // Quarantine it until the device is rebuilt without Streamline.
                nativeRecoveryRequired=true;
                BOO_LOG_WARN("Streamline","Frame Generation Off failed. Native presentation recovery required.");
            } else {
                BOO_LOG_WARN("Streamline","Frame Generation options failed. Rolled back to Off.");
            }
            forgetFrameGeneration();
            return false;
        }
        clearPresentationMeasurements();
        optionFrames=n;optionDynamic=dynamic;return true;
    }
    void resetFrameGeneration() {
        setFrames(0);
        history=tagged=sceneValid=false;
        stats.generatedPerFrame=0;
        if (fg) stats.state=requested==FrameGenerationMode::Off ? RendererFeatureState::Off : RendererFeatureState::Idle;
    }
    void failReflex(const char* reason, bool deviceFailed=false) {
        // Stop optional calls after a failure. Never submit anything to a lost device.
        if (!deviceFailed) {
            setFrames(0);
            if (reflex && optionsConfigured && lastReflex!=ReflexMode::Off)
                reflexOptions(sl::ReflexOptions{});
        }
        forgetFrameGeneration();
        clearLatency();
        reflex=pcl=simOpen=renderOpen=false;
        token=nullptr;
        stats.reflexState=RendererFeatureState::Unavailable;
        stats.effectiveReflex=ReflexMode::Off;
        stats.reflexReason=reason;
        stats.pclMessage=0;
        BOO_LOG_WARN("Streamline",std::string("Disabling latency integration: ")+reason);
    }
    void marker(sl::PCLMarker m) {
        if (!nativeRecoveryRequired && pcl && token && mark(m,*token)!=sl::Result::eOk) failReflex("marker_failed");
    }
    void updateLatency(const sl::ReflexState& state) {
        driverFlash=state.flashIndicatorDriverControlled;
        stats.clearLatency();
        if (!state.latencyReportAvailable) return;
        // One entry per rendered frame, independent of driver ordering or duplicates.
        FrameGenerationStats::LatencyWindow samples{};
        uint64_t newest=0;
        for (const auto& report : state.frameReport) {
            const double ms=reflexSimToGpuMs(report.frameID,latencyEpoch,frameIndex,
                                             report.simStartTime,report.gpuRenderEndTime);
            if (ms<=0) continue;
            samples[frameIndex-report.frameID]=ms;
            newest=std::max(newest,report.frameID);
        }
        if (newest<lastReport) return;
        if (newest>lastReport) reportTime=std::chrono::steady_clock::now();
        lastReport=newest;
        stats.setLatencySamples(samples);
    }
    ~Impl() {if (module) FreeLibrary(module);}
#endif
};
FrameGeneration::FrameGeneration():impl_(std::make_unique<Impl>()) {}
FrameGeneration::~FrameGeneration() {shutdown();}
bool FrameGeneration::needsNativeRecovery() const noexcept { return impl_->nativeRecoveryRequired; }
FrameGenerationStats FrameGeneration::stats() const noexcept {
    auto result=impl_->stats;
#ifdef BOO_HAS_STREAMLINE
    if (result.simToGpuMs>0 && std::chrono::steady_clock::now()-impl_->reportTime>std::chrono::milliseconds(500))
        result.clearLatency();
#endif
    return result;
}
void FrameGeneration::bypass(const char* reason) noexcept {
    // A candidate NVIDIA device may have failed before another adapter won.
    shutdown();
    impl_->stats.reflexReason=reason;
}

#ifdef BOO_HAS_STREAMLINE
namespace {
template<typename T> bool symbol(HMODULE module,const char* name,T*& pointer) {
    pointer=reinterpret_cast<T*>(GetProcAddress(module,name));return pointer!=nullptr;
}
template<typename T> bool featureSymbol(PFun_slGetFeatureFunction* load,sl::Feature id,const char* name,T*& out) {
    void* address=nullptr;
    if(load(id,name,address)!=sl::Result::eOk || !address) return false;
    out=reinterpret_cast<T*>(address);return true;
}
sl::float4x4 matrix(DirectX::FXMMATRIX m) {
    DirectX::XMFLOAT4X4 f; DirectX::XMStoreFloat4x4(&f,m);
    sl::float4x4 r;
    for(int i=0;i<4;++i) r[i]={f.m[i][0],f.m[i][1],f.m[i][2],f.m[i][3]};
    return r;
}
}
void FrameGeneration::load() {
    auto& s=*impl_;
    s.stats.reflexReason="runtime_missing";
    std::array<wchar_t,32768> exe{};
    const DWORD length=GetModuleFileNameW(nullptr,exe.data(),static_cast<DWORD>(exe.size()));
    if (!length || length>=exe.size()) return;
    s.pluginFolder=std::filesystem::path(exe.data()).parent_path()/L"streamline";
    const auto present=[&](const wchar_t* file) {
        const auto attributes=GetFileAttributesW((s.pluginFolder/file).c_str());
        return attributes!=INVALID_FILE_ATTRIBUTES && !(attributes&FILE_ATTRIBUTE_DIRECTORY);
    };
    if (!present(L"sl.interposer.dll") || !present(L"sl.common.dll") ||
        !present(L"sl.reflex.dll") || !present(L"sl.pcl.dll")) return;
    auto dll=s.pluginFolder/L"sl.interposer.dll";
    if (!sl::security::verifyEmbeddedSignature(dll.c_str())) {
        s.stats.reflexReason="signature_failed";
        BOO_LOG_WARN("Streamline","NVIDIA runtime signature verification failed");
        return;
    }
    s.stats.reflexReason="runtime_incompatible";
    s.module=LoadLibraryExW(dll.c_str(),nullptr,LOAD_LIBRARY_SEARCH_DLL_LOAD_DIR|LOAD_LIBRARY_SEARCH_SYSTEM32);
    if (!s.module || !symbol(s.module,"slInit",s.init) || !symbol(s.module,"slShutdown",s.shutdown) ||
        !symbol(s.module,"slSetD3DDevice",s.device) ||
        !symbol(s.module,"slIsFeatureSupported",s.supports) || !symbol(s.module,"slGetFeatureFunction",s.featureFn) ||
        !symbol(s.module,"slGetNewFrameToken",s.newToken)) return;
    s.fgLoaded=present(L"sl.dlss_g.dll") && present(L"nvngx_dlssg.dll") &&
        symbol(s.module,"slUpgradeInterface",s.upgrade) && symbol(s.module,"slSetTagForFrame",s.setTag) &&
        symbol(s.module,"slSetConstants",s.constants);
    sl::Preferences prefs{};
    const sl::Feature features[]{sl::kFeatureReflex,sl::kFeaturePCL,sl::kFeatureDLSS_G};
    // Streamline initializes NGX for presentation. Discover the SR/RR feature
    // binaries in the same NGX session so both render paths can run together.
    const auto reconstructionFolder=s.pluginFolder.parent_path()/L"dlss";
    const wchar_t* folders[]{s.pluginFolder.c_str(),reconstructionFolder.c_str()};
    prefs.pathsToPlugins=folders;prefs.numPathsToPlugins=2;prefs.featuresToLoad=features;prefs.numFeaturesToLoad=s.fgLoaded?3:2;
    prefs.flags=sl::PreferenceFlags::eUseManualHooking|sl::PreferenceFlags::eUseFrameBasedResourceTagging|sl::PreferenceFlags::eDisableDebugText;
    prefs.renderAPI=sl::RenderAPI::eD3D12;prefs.engine=sl::EngineType::eCustom;prefs.engineVersion="1.0";
    prefs.projectId="5b6c8338-1aa7-5abb-8586-78d064a60981";
    const auto initResult=s.init(prefs,sl::kSDKVersion);
    s.initialized=initResult==sl::Result::eOk;
    s.stats.reflexReason=s.initialized ? "awaiting_device" :
        initResult==sl::Result::eErrorDriverOutOfDate ? "driver_out_of_date" : "init_failed";
    BOO_LOG_INFO("Streamline",s.initialized ? "Signed Streamline runtime initialized" : "Runtime initialization unavailable");
    startupCheckpoint();
}
bool FrameGeneration::attach(ID3D12Device* dev) {
    auto& s=*impl_;
    if (!s.initialized || !dev) return false;
    const auto deviceResult=s.device(dev);
    if (deviceResult!=sl::Result::eOk) {
        s.stats.reflexReason=deviceResult==sl::Result::eErrorDriverOutOfDate ? "driver_out_of_date" : "device_failed";
        BOO_LOG_INFO("Streamline","Direct3D device registration returned "+std::to_string(static_cast<int>(deviceResult)));
        return false;
    }
    LUID id=dev->GetAdapterLuid();sl::AdapterInfo adapter{};
    adapter.deviceLUID=reinterpret_cast<uint8_t*>(&id);adapter.deviceLUIDSizeInBytes=sizeof(id);
    const auto reflexSupport=s.supports(sl::kFeatureReflex,adapter);
    const auto pclSupport=s.supports(sl::kFeaturePCL,adapter);
    const auto fgSupport=s.fgLoaded ? s.supports(sl::kFeatureDLSS_G,adapter) : sl::Result::eErrorFeatureNotSupported;
    s.pcl=pclSupport==sl::Result::eOk &&
        featureSymbol(s.featureFn,sl::kFeaturePCL,"slPCLSetMarker",s.mark) &&
        featureSymbol(s.featureFn,sl::kFeaturePCL,"slPCLSetOptions",s.pclOptions) &&
        featureSymbol(s.featureFn,sl::kFeaturePCL,"slPCLGetState",s.pclState);
    s.reflex=s.pcl && reflexSupport==sl::Result::eOk &&
        featureSymbol(s.featureFn,sl::kFeatureReflex,"slReflexSetOptions",s.reflexOptions) &&
        featureSymbol(s.featureFn,sl::kFeatureReflex,"slReflexGetState",s.reflexState) &&
        featureSymbol(s.featureFn,sl::kFeatureReflex,"slReflexSleep",s.sleep);
    if (s.reflex) {
        sl::ReflexState state{};
        if (s.reflexState(state)!=sl::Result::eOk) {
            s.reflex=false;
            s.stats.reflexReason="state_failed";
        } else if (!state.lowLatencyAvailable) {
            s.reflex=false;
            s.stats.reflexReason="low_latency_unavailable";
        } else {
            s.stats.reflexState=RendererFeatureState::Idle;
            s.stats.reflexReason="awaiting_frame";
        }
    } else {
        s.stats.reflexReason=reflexSupport==sl::Result::eErrorDriverOutOfDate ? "driver_out_of_date" :
            !s.pcl ? "pcl_unavailable" : reflexSupport!=sl::Result::eOk ? "unsupported" : "plugin_incompatible";
    }
    s.fg=s.reflex && fgSupport==sl::Result::eOk &&
        featureSymbol(s.featureFn,sl::kFeatureDLSS_G,"slDLSSGSetOptions",s.fgOptions) &&
        featureSymbol(s.featureFn,sl::kFeatureDLSS_G,"slDLSSGGetState",s.fgState);
    if(s.fg) {
        sl::DLSSGState state{};
        if(s.fgState(s.viewport,state,nullptr)==sl::Result::eOk) {
            s.stats.maxGeneratedPerFrame=state.numFramesToGenerateMax;s.minDimension=state.minWidthOrHeight;
            s.dynamicSupported=state.bIsDynamicMFGSupported==sl::Boolean::eTrue;
            s.stats.state=RendererFeatureState::Idle;
        } else s.forgetFrameGeneration();
    }
    BOO_LOG_INFO("Streamline","Frame Generation supported="+std::to_string(s.fg)+" (driver "+std::to_string(static_cast<int>(fgSupport))+"), Reflex supported="+std::to_string(s.reflex)+" (driver "+std::to_string(static_cast<int>(reflexSupport))+"), Reflex status="+s.stats.reflexReason+", PCL="+std::to_string(s.pcl)+", maximum generated="+std::to_string(s.stats.maxGeneratedPerFrame)+", minimum dimension="+std::to_string(s.minDimension));
    startupCheckpoint();
    return s.fg;
}
void FrameGeneration::shutdown() {
    auto& s=*impl_;
    if (s.initialized) {
        // slShutdown waits up to a second for the PCL thread, then unloads its library either way.
        // On a stalled PC that thread woke up in unloaded code. If the wait may have run out, keep
        // the library until exit; otherwise let it go, because a second start needs a fresh copy.
        HMODULE pcl=nullptr;
        (void)GetModuleHandleExW(0,(s.pluginFolder/L"sl.pcl.dll").c_str(),&pcl);
        const auto began=std::chrono::steady_clock::now();
        s.shutdown();
        if (pcl && std::chrono::steady_clock::now()-began<std::chrono::milliseconds(900)) FreeLibrary(pcl);
        s.initialized=false;
        s.reflex=s.pcl=s.fg=s.simOpen=s.renderOpen=false;
        s.token=nullptr;
        s.stats={};
        s.stats.reflexReason="shutdown";
    }
}
bool FrameGeneration::upgrade(void** native) {return impl_->fg && impl_->upgrade(native)==sl::Result::eOk;}
void FrameGeneration::disablePresentation() {
    impl_->setFrames(0);
    impl_->forgetFrameGeneration();
}
void FrameGeneration::beginSimulation(FrameGenerationMode mode,ReflexMode reflexMode) {
    auto& s=*impl_;
    if (!s.pcl || s.nativeRecoveryRequired) return;
    // A minimized or aborted frame may not have reached the render or present boundary.
    endSimulation();
    if (s.renderOpen) {s.marker(sl::PCLMarker::eRenderSubmitEnd);s.renderOpen=false;}
    if (!s.pcl) return;
    s.token=nullptr;s.sceneValid=false;s.tagged=false;
    s.requested=mode;
    if (mode==FrameGenerationMode::Off || reflexMode==ReflexMode::Off) s.resetFrameGeneration();
    if (s.nativeRecoveryRequired) return;
    if (s.reflex && (!s.optionsConfigured || s.lastReflex!=reflexMode)) {
        s.clearLatency();
        sl::ReflexOptions opts{};
        opts.mode=reflexMode==ReflexMode::Off ? sl::ReflexMode::eOff :
            reflexMode==ReflexMode::Boost ? sl::ReflexMode::eLowLatencyWithBoost : sl::ReflexMode::eLowLatency;
        if (s.reflexOptions(opts)!=sl::Result::eOk) {
            s.failReflex("options_failed");
            return;
        }
        s.lastReflex=reflexMode;
        s.optionsConfigured=true;
        // The Reflex options also update the PCL defaults. Bind to the input
        // thread here, not to the worker that created the graphics device.
        s.pclConfigured=false;
    }
    if (!s.pclConfigured) {
        sl::PCLOptions opts{};
        opts.idThread=GetCurrentThreadId();
        sl::PCLState state{};
        state.statsWindowMessage=0;
        if (s.pclOptions(opts)!=sl::Result::eOk || s.pclState(state)!=sl::Result::eOk) {
            s.failReflex("pcl_setup_failed");
            return;
        }
        s.stats.pclMessage=state.statsWindowMessage;
        s.pclConfigured=true;
    }
    ++s.frameIndex;
    if (s.newToken(s.token,&s.frameIndex)!=sl::Result::eOk || !s.token) {
        s.failReflex("token_failed");
        return;
    }
    if (s.reflex) {
        // Sleep and marker calls are required even when the user selects Off.
        // Streamline may signal a failed driver sleep solely via lowLatencyAvailable.
        sl::ReflexState state{};
        if (s.sleep(*s.token)!=sl::Result::eOk) {
            s.failReflex("sleep_failed");
            return;
        }
        if (s.reflexState(state)!=sl::Result::eOk || !state.lowLatencyAvailable) {
            s.failReflex("driver_state_unavailable");
            return;
        }
        s.stats.effectiveReflex=reflexMode;
        s.stats.reflexState=reflexMode==ReflexMode::Off ? RendererFeatureState::Off : RendererFeatureState::Active;
        s.stats.reflexReason=reflexMode==ReflexMode::Off ? "user_off" : "active";
        s.updateLatency(state);
    }
    s.marker(sl::PCLMarker::eSimulationStart);
    s.simOpen=s.pcl;
}
void FrameGeneration::recordInputMarkers(bool ping, bool triggerFlash) {
    auto& s=*impl_;
    if (!s.simOpen) return;
    if (ping) s.marker(sl::PCLMarker::ePCLatencyPing);
    if (triggerFlash && s.driverFlash) s.marker(sl::PCLMarker::eTriggerFlash);
}
void FrameGeneration::endSimulation() {auto& s=*impl_;if(s.simOpen) {s.marker(sl::PCLMarker::eSimulationEnd);s.simOpen=false;}}
void FrameGeneration::beginRender() {auto& s=*impl_;if(s.token) {s.marker(sl::PCLMarker::eRenderSubmitStart);s.renderOpen=s.pcl;}}
bool FrameGeneration::needsInputs() const noexcept {
    const auto& s=*impl_;
    return frameGenerationReady(s.requested,s.fg,s.token!=nullptr,s.stats.reflexState);
}
bool FrameGeneration::hasScene() const noexcept {return needsInputs() && impl_->sceneValid;}
void FrameGeneration::invalidate() {
    impl_->resetFrameGeneration();
    impl_->clearPresentationMeasurements();
    impl_->clearLatency();
}
void FrameGeneration::scene(const M1CameraState& cam,ID3D12Resource* depth,ID3D12Resource* motion,uint32_t w,uint32_t h,const float* jitter,bool reset) {
    auto& s=*impl_; if(!needsInputs() || !depth || !motion || !w || !h) return;
    using namespace DirectX;
    XMVECTOR eye=XMVectorSet(cam.eye[0],cam.eye[1],cam.eye[2],1), target=XMVectorSet(cam.target[0],cam.target[1],cam.target[2],1);
    XMVECTOR up=XMVectorSet(cam.up[0],cam.up[1],cam.up[2],0), forward=XMVector3Normalize(target-eye);
    XMVECTOR right=XMVector3Normalize(XMVector3Cross(up,forward));up=XMVector3Cross(forward,right);
    const float aspect=float(w)/h;
    auto projection=XMMatrixPerspectiveFovLH(cam.fovYRadians,aspect,0.1f,3200.f);
    auto view=XMMatrixLookAtLH(eye,target,up), vp=view*projection;
    auto previous=(s.history && !reset) ? XMLoadFloat4x4(&s.previousViewProjection) : vp;
    auto& c=s.camera;
    c.cameraViewToClip=matrix(projection);c.clipToCameraView=matrix(XMMatrixInverse(nullptr,projection));
    c.clipToPrevClip=matrix(XMMatrixInverse(nullptr,vp)*previous);c.prevClipToClip=matrix(XMMatrixInverse(nullptr,previous)*vp);
    c.clipToLensClip=matrix(XMMatrixIdentity());c.cameraPinholeOffset={0.f,0.f};
    c.jitterOffset={jitter?jitter[0]:0.f,jitter?jitter[1]:0.f};c.mvecScale={1.f/w,1.f/h};
    auto direction=[](FXMVECTOR v) {return sl::float3{XMVectorGetX(v),XMVectorGetY(v),XMVectorGetZ(v)};};
    c.cameraPos=direction(eye);c.cameraFwd=direction(forward);c.cameraUp=direction(up);c.cameraRight=direction(right);
    c.cameraNear=.1f;c.cameraFar=3200.f;c.cameraAspectRatio=aspect;c.cameraFOV=cam.fovYRadians;
    c.depthInverted=sl::Boolean::eFalse;c.cameraMotionIncluded=sl::Boolean::eTrue;c.motionVectors3D=sl::Boolean::eFalse;
    c.reset=reset || !s.history ? sl::Boolean::eTrue : sl::Boolean::eFalse;
    XMStoreFloat4x4(&s.previousViewProjection,vp);s.inputW=w;s.inputH=h;s.depth=depth;s.motion=motion;s.sceneValid=true;
}
void FrameGeneration::tag(ID3D12GraphicsCommandList* cmd,ID3D12Resource* hudless,ID3D12Resource* alpha) {
    auto& s=*impl_;if(!hasScene() || !hudless || !alpha) return;
    const auto display=hudless->GetDesc();const auto w=static_cast<uint32_t>(display.Width),h=display.Height;
    if (std::min(w,h)<s.minDimension || !s.stats.maxGeneratedPerFrame) return;
    const auto read=static_cast<uint32_t>(D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
    auto resource=[&](ID3D12Resource* r) {return sl::Resource{sl::ResourceType::eTex2d,r,nullptr,nullptr,read};};
    auto depth=resource(s.depth),mv=resource(s.motion),scene=resource(hudless),ui=resource(alpha);
    sl::Extent input{};input.width=s.inputW;input.height=s.inputH;
    sl::Extent region{};region.width=w;region.height=std::min(h,static_cast<uint32_t>(std::lround(w*s.inputH/double(s.inputW))));
    region.width=std::min(w,static_cast<uint32_t>(std::lround(h*s.inputW/double(s.inputH))));region.left=(w-region.width)/2;region.top=(h-region.height)/2;
    const auto life=sl::ResourceLifecycle::eValidUntilPresent;
    sl::ResourceTag tags[]{ {&depth,sl::kBufferTypeDepth,life,&input}, {&mv,sl::kBufferTypeMotionVectors,life,&input},
        {&scene,sl::kBufferTypeHUDLessColor,life,&region}, {&ui,sl::kBufferTypeUIAlpha,life,&region},
        {nullptr,sl::kBufferTypeBackbuffer,life,&region} };
    auto result=s.constants(s.camera,*s.token,s.viewport);
    if(result==sl::Result::eOk) result=s.setTag(*s.token,s.viewport,tags,5,cmd);
    if(result!=s.lastTagResult) {
        BOO_LOG_INFO("Streamline","Frame input status changed to "+std::to_string(static_cast<int>(result)));
        s.lastTagResult=result;
    }
    if(result!=sl::Result::eOk) {
        disablePresentation();
        return;
    }
    const auto effective=availableFrameGenerationMode(s.requested,s.stats.maxGeneratedPerFrame);
    const uint32_t generated=effective==FrameGenerationMode::Auto ? 1u : static_cast<uint32_t>(effective)-1u;
    s.tagged=s.setFrames(generated,effective==FrameGenerationMode::Auto && s.dynamicSupported);
    s.history=s.tagged;
}
void FrameGeneration::beforePresent() {
    auto& s=*impl_;if(!s.tagged) s.resetFrameGeneration();if(s.renderOpen) {s.marker(sl::PCLMarker::eRenderSubmitEnd);s.renderOpen=false;}
    s.marker(sl::PCLMarker::ePresentStart);
}
void FrameGeneration::afterPresent(bool presented, bool deviceFailed) {
    auto& s=*impl_;
    if (deviceFailed) {
        if (s.pcl) s.failReflex("present_failed",true);
        s.clearPresentationMeasurements();
        return;
    }
    s.marker(sl::PCLMarker::ePresentEnd);
    s.token=nullptr;
    if(!presented) {
        invalidate();
        return;
    }
    sl::DLSSGState state{};uint32_t shown=1;
    const bool stateAvailable=s.fg && s.fgState(s.viewport,state,nullptr)==sl::Result::eOk;
    if(stateAvailable) {
        s.stats.maxGeneratedPerFrame=state.numFramesToGenerateMax;s.minDimension=state.minWidthOrHeight;
        s.dynamicSupported=state.bIsDynamicMFGSupported==sl::Boolean::eTrue;
        const auto status=static_cast<uint32_t>(state.status);
        if(status!=s.lastStatus) {
            BOO_LOG_INFO("Streamline","Frame Generation runtime status changed to "+std::to_string(status));
            s.lastStatus=status;
        }
        if(s.tagged && status) {
            // Configuration errors persist for the life of this device.
            // Size, display format, and Reflex availability can change next frame.
            constexpr uint32_t invalidIntegration =
                static_cast<uint32_t>(sl::DLSSGStatus::eFailCommonConstantsInvalid) |
                static_cast<uint32_t>(sl::DLSSGStatus::eFailGetCurrentBackBufferIndexNotCalled);
            if(status & invalidIntegration) disablePresentation();
            else s.resetFrameGeneration();
            s.clearPresentationMeasurements();
            return;
        }
        if(s.tagged) {
            shown=state.numFramesActuallyPresented;
            s.stats.state=shown>1 ? RendererFeatureState::Active : RendererFeatureState::Idle;
        }
    } else if(s.fg) {
        disablePresentation();
        return;
    }
    s.stats.framesActuallyPresented=shown;s.stats.generatedPerFrame=shown>1 ? shown-1 : 0;
    const auto now=std::chrono::steady_clock::now();
    if(s.sampled.time_since_epoch().count()==0) s.sampled=now;
    ++s.baseSamples;s.displaySamples+=shown;
    double elapsed=std::chrono::duration<double>(now-s.sampled).count();
    if(elapsed>=0.5) {s.stats.renderedFps=s.baseSamples/elapsed;s.stats.displayedFps=s.displaySamples/elapsed;s.baseSamples=s.displaySamples=0;s.sampled=now;}
}
#else
void FrameGeneration::load() {}
void FrameGeneration::shutdown() {}
bool FrameGeneration::attach(ID3D12Device*) {return false;}
bool FrameGeneration::upgrade(void**) {return false;}
void FrameGeneration::disablePresentation() {}
void FrameGeneration::beginSimulation(FrameGenerationMode,ReflexMode) {}
void FrameGeneration::recordInputMarkers(bool,bool) {}
void FrameGeneration::endSimulation() {}
void FrameGeneration::beginRender() {}
void FrameGeneration::beforePresent() {}
void FrameGeneration::afterPresent(bool,bool) {}
void FrameGeneration::invalidate() {}
bool FrameGeneration::needsInputs() const noexcept {return false;}
bool FrameGeneration::hasScene() const noexcept {return false;}
void FrameGeneration::scene(const M1CameraState&,ID3D12Resource*,ID3D12Resource*,uint32_t,uint32_t,const float*,bool) {}
void FrameGeneration::tag(ID3D12GraphicsCommandList*,ID3D12Resource*,ID3D12Resource*) {}
#endif
}
