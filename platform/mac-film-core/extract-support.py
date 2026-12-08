#!/usr/bin/env python3
"""Extract platform-independent helpers from otherwise Windows-only units."""
import pathlib
import sys

api = pathlib.Path('src/core/api.cpp').read_text()
clock = pathlib.Path('src/core/clock.cpp').read_text()
def between(source, start, end):
    if source.count(start) != 1 or end not in source[source.index(start):]:
        raise SystemExit('Shared helper changed; update the Mac film core build')
    first = source.index(start)
    return source[first:source.index(end, first)]

helper = between(api, 'std::string toLowerAscii(', '} // namespace')
edition = between(api, 'bool parseEdition(', 'bool parseQualityPreset(')
seconds = between(clock, 'double TimelineClock::samplesToSeconds(', 'int64_t TimelineClock::secondsToSamples(')
pathlib.Path(sys.argv[1]).write_text('''#include "boo/api.hpp"
#include "boo/clock.hpp"
#include <algorithm>
#include <cctype>
namespace boo {
namespace {
''' + helper + '''}
''' + edition + seconds + '''}
''')
