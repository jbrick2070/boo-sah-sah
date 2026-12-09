#!/usr/bin/env python3
"""Add diagnostics, without changing branches, to a scratch pinned Syphon SDK."""
from pathlib import Path
import sys
root=Path(sys.argv[1])
def change(name, old, new):
 p=root/name;s=p.read_text()
 if s.count(old)!=1:raise SystemExit('Pinned source marker changed: '+name)
 p.write_text(s.replace(old,new))
change('SyphonCFMessageReceiver.m',
       '_port = CFMessagePortCreateLocal(kCFAllocatorDefault, (CFStringRef)name, MessageReturnCallback, &context, NULL);',
       '_port = CFMessagePortCreateLocal(kCFAllocatorDefault, (CFStringRef)name, MessageReturnCallback, &context, NULL);\n            fprintf(stderr,"DIAG CFMessagePortCreateLocal name=%s result=%s\\n",name.UTF8String,_port ? "created" : "NULL");')
change('SyphonCFMessageSender.m',
       'CFMessagePortRef port = CFMessagePortCreateRemote(kCFAllocatorDefault, (CFStringRef)name);',
       'CFMessagePortRef port = CFMessagePortCreateRemote(kCFAllocatorDefault, (CFStringRef)name);\n        fprintf(stderr,"DIAG CFMessagePortCreateRemote name=%s result=%s\\n",name.UTF8String,port ? "created" : "NULL");')
change('SyphonServerConnectionManager.m',
       'if(_connection == nil)',
       'fprintf(stderr,"DIAG SyphonMessageReceiver result=%s\\n",_connection ? "created" : "nil");\n            if(_connection == nil)')
change('SyphonServerBase.m',
       'if (![_connectionManager start])\n        {\n            return nil;\n        }',
       'BOOL diagnosticStarted = [_connectionManager start];\n        fprintf(stderr,"DIAG ServerConnectionManager start=%s\\n",diagnosticStarted ? "YES" : "NO");\n        if (!diagnosticStarted)\n        {\n            return nil;\n        }')
for name in ('SyphonCFMessageReceiver.m','SyphonCFMessageSender.m','SyphonServerConnectionManager.m','SyphonServerBase.m'):
 p=root/name;p.write_text('#include <stdio.h>\n'+p.read_text())
