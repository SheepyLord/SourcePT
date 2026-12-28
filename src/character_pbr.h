#pragma once
#include <array>
#include <atomic>
#include <memory>
#include <string>
#include <remix/remix_c.h>

namespace proxy::characters {

// Only SourcePT's own imported character material names, including the
// translucent and opaque passes of a partially transparent part.
struct Maps {
  std::array<std::wstring, 4> files; // normal, roughness, metalness, emission
  uint64_t key = 0;
  bool openGL = false, packed = false;
  std::atomic<bool> failed{false};
};

// The Lua API takes content digests, never source paths. Clearing a slot
// stops using that map. An empty set restores the original material.
bool set(const std::string &name, const std::array<std::string, 4> &digests, bool openGL, bool packed,
         bool propNormal = false);
void clear();
std::shared_ptr<Maps> lookup(const char *name);
// Source normal map for a material with no explicit local normal override.
struct SourceNormal {
  uint64_t texture = 0;
  bool ssbump = false;
};
uint64_t variantHash(const Maps &maps, uint64_t albedo, bool nearest, SourceNormal normal);
remixapi_MaterialHandle create(remixapi_Interface &api, Maps &maps, uint64_t hash, uint64_t albedo,
                               uint64_t legacy, bool nearest, SourceNormal normal);

} // namespace proxy::characters
