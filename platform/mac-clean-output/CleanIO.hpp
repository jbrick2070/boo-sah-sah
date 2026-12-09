#pragma once
#include <cerrno>
#include <cstdint>
#include <poll.h>
#include <sys/socket.h>
#include <unistd.h>
// I/O is only performed on background threads or in the private receiver.
inline bool cleanTransfer(int fd,void* data,size_t size,bool sendData,int timeoutMs) {
    auto* bytes=static_cast<uint8_t*>(data); size_t done=0;
    while(done<size) {
        pollfd p{fd,short(sendData?POLLOUT:POLLIN),0}; int ready;
        do { ready=poll(&p,1,timeoutMs); } while(ready<0 && errno==EINTR);
        if(ready<=0 || (p.revents&(POLLERR|POLLNVAL))) return false;
        ssize_t n=sendData?send(fd,bytes+done,size-done,0):recv(fd,bytes+done,size-done,0);
        if(n<0 && (errno==EINTR || errno==EAGAIN)) continue;
        if(n<=0) return false;
        done+=size_t(n);
    }
    return true;
}
