// Decodes a square image file to RGBA bytes as stored, without colour management. Throws if it cannot.
#pragma once
#include <cstdint>
#include <string>
#include <vector>

std::vector<uint8_t> loadImage(const std::string& path, uint32_t size);
