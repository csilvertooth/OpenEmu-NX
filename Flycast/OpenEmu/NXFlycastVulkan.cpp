// Copyright (c) 2026 Chris Silvertooth. SPDX-License-Identifier: BSD-3-Clause
#include "rend/vulkan/vulkan_context.h"
#include <stdexcept>

// Flycast owns this single context in wsi/switcher.cpp. Keep Vulkan-Hpp in
// C++ so Metal surface types have the same definitions as the renderer.
extern VulkanContext theVulkanContext;

void nx_dc_init_surface(void *layer) {
    theVulkanContext.setWindow(layer);
    if (!theVulkanContext.init())
        throw std::runtime_error("Dreamcast could not initialize MoltenVK.");
    fprintf(stderr, "Dreamcast Vulkan: %s, %s\n", theVulkanContext.getDriverName().c_str(),
            theVulkanContext.getDriverVersion().c_str());
}

void nx_dc_present() { theVulkanContext.Present(); }

void nx_dc_term_surface() {
    theVulkanContext.term();
    theVulkanContext.setWindow(nullptr);
}

#ifdef TARGET_MAC
void *nx_dc_completed_texture() { return theVulkanContext.completedMetalTexture(); }
#endif
