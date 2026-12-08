#!/usr/bin/env python3
"""Adapt the shared cue parser's Windows SHA-256 routine for a Mac test build."""
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text()
includes = '#include <windows.h>\n#include <bcrypt.h>'
if source.count(includes) != 1:
    raise SystemExit('Windows hash includes changed; update the Mac cue adapter')
source = source.replace(includes, '#include <CommonCrypto/CommonDigest.h>')
start = source.index('std::string fileSha256(')
end = source.index('\nbool isValidPreferredEngine(', start)
source = source[:start] + '''std::string fileSha256(const std::filesystem::path& path) {
    std::ifstream stream(path, std::ios::binary);
    if (!stream) return {};
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    std::array<unsigned char, 64 * 1024> buffer{};
    while (stream.read(reinterpret_cast<char*>(buffer.data()), buffer.size()) || stream.gcount() > 0) {
        CC_SHA256_Update(&context, buffer.data(), static_cast<CC_LONG>(stream.gcount()));
    }
    if (!stream.eof() || stream.bad()) return {};
    std::array<unsigned char, CC_SHA256_DIGEST_LENGTH> digest{};
    CC_SHA256_Final(digest.data(), &context);
    static constexpr char hex[] = "0123456789abcdef";
    std::string result;
    result.reserve(64);
    for (unsigned char byte : digest) { result += hex[byte >> 4]; result += hex[byte & 15]; }
    return result;
}
''' + source[end:]
pathlib.Path(sys.argv[2]).write_text(source)
