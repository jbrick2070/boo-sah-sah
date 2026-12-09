// Included by the coordinator test after its source-derived ray/consumer helpers.
class GateProvider final : public GeneratedGeometry {
  public:
    mutable std::atomic<bool> park{false};
    dispatch_semaphore_t entered=dispatch_semaphore_create(0),resume=dispatch_semaphore_create(0);
    const std::vector<boo::scene::Mesh> &meshes() const noexcept override {
        static const std::vector<boo::scene::Mesh> empty; return empty;
    }
    bool packets(const boo::FrameContext &,const boo::scene::Evaluation &,
                 std::vector<boo::scene::Packet> &,std::string &) const override {
        if(park.exchange(false)) {dispatch_semaphore_signal(entered);waitSem(resume);}
        return true;
    }
};
void verifyCurrent(GPU &gpu,std::shared_ptr<const Catalog> cat,const fs::path &libs) {
    std::string why;
    auto provider=std::make_shared<GateProvider>();
    auto c=Coordinator::create(gpu.d,cat,provider,1,why);ok(bool(c),why.c_str());c->enableCurrentPipeline();
    auto control=Atlas::create(gpu.d,cat,why);ok(bool(control),why.c_str());
    auto demand=[](int sec,uint64_t timeline=11){auto d=at(sec,timeline);d.coverage=Coverage::CatalogWithGeneratedGeometry;return d;};
    auto first=demand(105);c->reset(first.timeline,first.sceneRevision);
    ok(c->primeCurrent(first).state==A::Pending,"Cold mesh should queue");
    eventually(*c,first);
    auto refFirst=control->prepare(first.frame,first.camera,first.scene.aspect,why);
    ok(bool(refFirst),why.c_str());
    auto entered=dispatch_semaphore_create(0),release=dispatch_semaphore_create(0);
    c->testGate(entered,release);waitSem(entered); // deliberately block the entire preparation worker
    struct Gate {dispatch_semaphore_t s;~Gate(){if(s)dispatch_semaphore_signal(s);}} gate{release};
    size_t maxBytes=0,modified=0;id<MTLBuffer> immutableVertices=nil,immutableIndices=nil;
    for(unsigned n=1;n<=5;n++) {
        auto d=first;d.frame.samplePosition+=n*800;d.frame.presentationFrame+=n;
        d.frame.moodIrisAngle += .05f*float(n);
        d.camera=macfilm::filmCamera(d.frame.samplePosition);
        // This camera differs from the authored path. It must affect the actual geometry selection.
        d.camera.eye[0]+=.018f*float(n);derived(d);
        auto primed=c->primeCurrent(d);
        ok(primed.state==A::Pending && primed.reason.find("triangles available")!=std::string::npos,"Warm worker-independent prime");
        auto cb=[gpu.q commandBuffer];id<MTLSharedEvent> event=[gpu.d newSharedEvent];
        [cb encodeWaitForEvent:event value:1]; // current build cannot wait for GPU execution
        for(unsigned mutation=0;mutation<8;++mutation) {
            auto bad=d;
            if(mutation==0)bad.frame.audioReactive.low+=.03125f;
            if(mutation==1)bad.scene.sunScale+=.01f;
            if(mutation==2)bad.editionToken+=2;
            if(mutation==3){bad.camera.eye[0]+=.5f;derived(bad);}
            if(mutation==4)bad.sceneRevision++;
            if(mutation==5)bad.timeline++;
            if(mutation==6)bad.coverage=Coverage::FullFilm;
            if(mutation==7)bad.needsDeformedTriangles=true;
            auto rejected=c->acquireFor(bad,cb);
            ok(!rejected.snapshot && rejected.state!=A::Ready,"Changed prime/acquire input received current TLAS");
        }
        auto invalid=d;invalid.editionToken|=1;
        ok(c->acquireFor(invalid,cb).state==A::Invalid,"Mismatched edition token bit accepted");
        auto unretained=[gpu.q commandBufferWithUnretainedReferences];
        ok(!c->acquireFor(d,unretained).snapshot,"Current build accepted unretained command");
        auto got=c->acquireFor(d,cb);
        ok(got.state==A::Ready && got.snapshot && got.snapshot->currentBuildBytes>0,got.reason.c_str());
        auto s=got.snapshot;ok(s->currentBuildBytes<=Coordinator::currentByteBudget && s->newlyBuilt==0,"Transient budget/cold BLAS violation");
        ok(cb.status==MTLCommandBufferStatusNotEnqueued && event.signaledValue==0,"Current preparation submitted or waited for GPU");
        ok(c->acquireFor(d,[gpu.q commandBuffer]).state==A::InFlightLimit,"Current build exceeded in-flight cap");
        if(n==1){immutableVertices=s->vertices;immutableIndices=s->indices;}
        ok(s->vertices==immutableVertices && s->indices==immutableIndices,"Immutable triangle streams replaced");
        auto ref=control->prepare(d.frame,d.camera,d.scene.aspect,why);ok(bool(ref),why.c_str());
        ok(ref->origins.size()==s->origins.size() && ref->cityRasterPackets==s->cityRasterPackets &&
           ref->sceneInstances.length==s->sceneInstances.length && !memcmp(ref->sceneInstances.contents,s->sceneInstances.contents,s->sceneInstances.length),
           "Current TLAS metadata differs from independently built exact frame");
        for(size_t i=0;i<s->origins.size();++i) {const auto &a=s->origins[i],&b=ref->origins[i];
            ok(a.city==b.city && a.rayOnly==b.rayOnly && a.mesh==b.mesh && a.submesh==b.submesh && a.actorOrPlacement==b.actorOrPlacement && a.mask==b.mask && a.generated==b.generated,"Origin/mask mismatch");
        }
        if(s->sceneInstances.length!=refFirst->sceneInstances.length || memcmp(s->sceneInstances.contents,refFirst->sceneInstances.contents,s->sceneInstances.length))++modified;
        Evaluation e;ok(evaluate(*cat,d.frame,d.camera,e,why,{d.scene.aspect,true}),why.c_str());
        auto referenceCB=[gpu.q commandBuffer];
        auto expected=encode(gpu,referenceCB,*ref,*cat,e,libs);[referenceCB commit];[referenceCB waitUntilCompleted];
        ok(referenceCB.status==MTLCommandBufferStatusCompleted,"Reference shader failed");
        auto actual=encode(gpu,cb,*s,*cat,e,libs);maxBytes=std::max(maxBytes,s->currentBuildBytes);
        std::weak_ptr<const Snapshot> lease=s;got.snapshot.reset();s.reset();
        [cb commit];ok(!lease.expired() && event.signaledValue==0,"Event-gated TLAS dropped early");
        if(n==5){c->reset(d.timeline+1,d.sceneRevision);ok(!c->acquireFor(d,[gpu.q commandBuffer]).snapshot,"Old timeline accepted after reset");}
        event.signaledValue=1;[cb waitUntilCompleted];ok(cb.status==MTLCommandBufferStatusCompleted,cb.error.localizedDescription.UTF8String);
        ok(actual.hits.length==expected.hits.length && !memcmp(actual.hits.contents,expected.hits.contents,actual.hits.length),"Same-command traversal differs from exact reference");
        if(!libs.empty())ok(!memcmp(actual.ambient.contents,expected.ambient.contents,actual.ambient.length),"Original ambient shader differs from exact reference");
        size_t hits=0;auto h=(const Hit *)actual.hits.contents;for(size_t i=0;i<actual.rays.size();++i) hits+=h[i].t>0;
        ok(hits && hits<actual.rays.size(),"Trivial hit comparison");
        ok(lease.expired(),"Completed current scene retained");
    }
    ok(modified==5,"Moving/animated geometry proof used stale instances");
    dispatch_semaphore_signal(release);gate.s=nil;
    auto other=demand(250,first.timeline+1);eventually(*c,first=demand(105,other.timeline));
    auto cold=c->primeCurrent(other);ok(cold.state==A::Pending,"Expected warm geometry probe");
    auto coldCB=[gpu.q commandBuffer];auto miss=c->acquireFor(other,coldCB);
    ok(!miss.snapshot && miss.state==A::Pending && miss.reason.find("unbuilt triangles")!=std::string::npos,"Cold act bypassed missing BLAS fallback");
    eventually(*c,other);
    // Park the provider inside the shared evaluator. A render-owner lock wait would
    // time out inside the worker; the intended path returns Busy before it is released.
    auto busy=other;busy.frame.presentationFrame++;provider->park=true;
    (void)c->prefetch(busy);waitSem(provider->entered);
    auto current=other;current.frame.presentationFrame+=2;
    c->primeCurrent(current);auto refused=c->acquireFor(current,[gpu.q commandBuffer]);
    dispatch_semaphore_signal(provider->resume);
    ok(refused.state==A::Busy && refused.reason=="Current scene evaluator busy","Render owner waited for a busy evaluator");
    auto huge=control->completedGeometry();auto tiny=[gpu.q commandBuffer];
    auto rejected=huge->encodeCurrent(first.frame,first.camera,first.scene.aspect,tiny,1,why);
    ok(!rejected && why.find("budget exceeded")!=std::string::npos,"Tiny byte budget bypassed");
    printf("PASS 5 consecutive distinct exact frames; 320 ray queries and original ambient outputs matched independent synchronous builds. Worker blocked throughout. GPU dependencies/lifetimes, cold act, stale camera/lighting/edition/timeline, incomplete coverage and flight/byte limits passed. Peak per-command bytes %zu.\n",maxBytes);
}
