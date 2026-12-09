#include "EditionState.hpp"
#include <atomic>
#include <cstdio>
#include <cstdlib>
#include <thread>
static void check(bool ok,const char* why){if(!ok){std::fprintf(stderr,"FAIL edition state: %s\n",why);std::exit(1);}}
int main(){
 macfilm::EditionState state;auto family=state.snapshot();check(!state.midnight(family)&&!state.generation(family),"Family default");
 check(state.set(false)==family,"unchanged Family generation");auto midnight=state.set(true);check(state.midnight(midnight)&&state.generation(midnight)==1,"first change");check(state.set(true)==midnight,"unchanged Midnight generation");auto again=state.set(false);check(!state.midnight(again)&&state.generation(again)==2&&again!=family,"Family return must not reuse old token");
 std::atomic<bool> done{false},bad{false};std::thread reader([&]{uint64_t last=0;while(!done.load(std::memory_order_acquire)){auto token=state.snapshot(),generation=state.generation(token);if(generation<last || state.midnight(token)!=(generation%2==1))bad.store(true);last=generation;}});
 for(int i=0;i<100000;++i)state.set((i&1)==0);done.store(true,std::memory_order_release);reader.join();
 check(!bad.load(),"torn or regressing edition snapshot");check(state.generation(state.snapshot())==100002,"generation count");
 std::puts("PASS default, same-value no-op, stale token rejection and 100000 concurrent edition changes");
}
