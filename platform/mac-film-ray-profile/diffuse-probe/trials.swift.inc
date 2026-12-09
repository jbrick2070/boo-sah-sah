    for index in 0..<12 {
        let (live, camera) = try sample(index)
        if index == 7 { try prefetch(graph, live, camera) }
        _ = try draw(graph, live)
    }
    let (live, camera) = try sample(12)
    let traceFirst = ProcessInfo.processInfo.environment["BOO_DIFFUSE_PROBE_TRACE_FIRST"] == "1"
    let plain = StageTrace()
    let instrumented = StageTrace()
    var first = [String: Any]()
    if traceFirst {
        first = try draw(graph, live, trace: instrumented, paths: true, expectCurrent: true)
    }
    let plainInputs = try draw(graph, live, trace: plain, expectCurrent: true)
    try log(["trial": "stock-reference", "frame": live.frame, "traceFirst": traceFirst,
             "result": plainInputs, "hashes": plain.hashes])
    for attempt in 0..<5 {
        try autoreleasepool {
            let trial = StageTrace()
            let result = try draw(graph, live, trace: trial, expectCurrent: true)
            try log(["trial": "stock-repeat", "attempt": attempt, "frame": live.frame, "result": result,
                     "hash": trial.finalHash, "delta": try plain.compare(to: trial)])
        }
    }
    if !traceFirst {
        first = try draw(graph, live, trace: instrumented, paths: true, expectCurrent: true)
    }
    try log(["trial": "trace-reference", "frame": live.frame, "result": first,
             "hashes": instrumented.hashes, "delta": try plain.compare(to: instrumented)])
    for attempt in 0..<18 {
        try autoreleasepool {
            let trial = StageTrace()
            let result = try draw(graph, live, trace: trial, paths: true, expectCurrent: true)
            try log(["trial": "trace-fresh", "attempt": attempt, "frame": live.frame, "result": result,
                     "hash": trial.finalHash, "delta": try instrumented.compare(to: trial)])
        }
    }
    if ProcessInfo.processInfo.environment["BOO_DIFFUSE_PROBE_REORDER"] == "1" {
        setenv("BOO_DIFFUSE_PROBE_REVERSE_DESCRIPTORS", "1", 1)
        defer { unsetenv("BOO_DIFFUSE_PROBE_REVERSE_DESCRIPTORS") }
        for attempt in 0..<4 {
            try autoreleasepool {
                let trial = StageTrace()
                let result = try draw(graph, live, trace: trial, paths: true, expectCurrent: true)
                try log(["trial": "trace-reversed", "attempt": attempt, "frame": live.frame, "result": result,
                         "hash": trial.finalHash, "delta": try instrumented.compare(to: trial)])
            }
        }
    }
    try prefetch(graph, live, camera)
    let shared = StageTrace()
    let sharedInputs = try draw(graph, live, trace: shared, paths: true, expectCurrent: false)
    try log(["trial": "trace-shared-reference", "frame": live.frame, "result": sharedInputs,
             "hashes": shared.hashes, "delta": try instrumented.compare(to: shared)])
    for attempt in 0..<4 {
        try autoreleasepool {
            let trial = StageTrace()
            let result = try draw(graph, live, trace: trial, paths: true, expectCurrent: false)
            try log(["trial": "trace-shared", "attempt": attempt, "frame": live.frame, "result": result,
                     "hash": trial.finalHash, "delta": try shared.compare(to: trial)])
        }
    }
    print("Traced four authored diffuse paths at eleven receivers, audio frame \(live.frame)")
}

try runTrace()
try stream.close()
