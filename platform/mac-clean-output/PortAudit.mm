#import "PortAudit.h"
#include <mach/mach.h>
NSArray<NSNumber*>* CleanRegisteredPortsSnapshot(void) {
    mach_port_array_t ports=nullptr; mach_msg_type_number_t count=0;
    if(mach_ports_lookup(mach_task_self(),&ports,&count)!=KERN_SUCCESS) return nil;
    NSMutableArray<NSNumber*>* values=[NSMutableArray arrayWithCapacity:count];
    for(mach_msg_type_number_t i=0;i<count;++i) {
        [values addObject:@(ports[i])];
        if(MACH_PORT_VALID(ports[i])) mach_port_deallocate(mach_task_self(),ports[i]);
    }
    if(ports) vm_deallocate(mach_task_self(),reinterpret_cast<vm_address_t>(ports),count*sizeof(mach_port_t));
    return values;
}
