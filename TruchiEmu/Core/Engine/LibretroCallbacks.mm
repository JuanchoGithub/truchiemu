#import "LibretroCallbacks.h"
#import "LibretroGlobals.h"
#import "LibretroBridgeImpl.h"
#import "SaveDirectoryBridge.h"
#import <dlfcn.h>
#include <unordered_map>
#include <string>

int16_t g_input_state[MAX_PLAYERS][32] = {0};
int16_t g_analog_state[MAX_PLAYERS][2][2] = {0};
int16_t g_analog_button_state[MAX_PLAYERS][32] = {0};
BOOL g_turbo_state[MAX_PLAYERS][32] = {NO};
int g_turbo_counter[MAX_PLAYERS][32] = {0};
BOOL g_turbo_active[MAX_PLAYERS][32] = {NO};
const int g_turbo_rate = 6;
int g_turbo_fireButton[MAX_PLAYERS][32] = {0};

// Keyboard callback storage (set by RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK)
struct retro_keyboard_callback g_keyboard_callback = {NULL};
BOOL g_keyboard_callback_registered = NO;

BOOL g_analog_as_mouse_enabled[MAX_PLAYERS] = {YES};
float g_analog_as_mouse_sensitivity[MAX_PLAYERS] = {0.8f};
float g_analog_as_mouse_deadzone[MAX_PLAYERS] = {0.15f};
int g_analog_as_mouse_stick_index[MAX_PLAYERS] = {0};

FramePollCallback g_frame_poll_callback = NULL;

// Memory map types (RETRO_ENVIRONMENT_SET_MEMORY_MAPS).
// Not defined in the bundled libretro.h, so define them locally here.
struct retro_memory_descriptor {
    uint64_t flags;
    void *ptr;
    size_t offset;
    size_t start;
    size_t len;
    const char *addrspace;
};

struct retro_memory_map {
    const struct retro_memory_descriptor *descriptors;
    unsigned num_descriptors;
};

// Memory map descriptors (set by RETRO_ENVIRONMENT_SET_MEMORY_MAPS).
// Cores like RustyNES use this to expose VRAM (RETRO_MEMDESC_VIDEO_RAM).
static struct retro_memory_descriptor g_memory_descriptors[64] = {{0}};
static unsigned g_memory_descriptor_count = 0;

/// Look up a memory descriptor by flag (e.g. RETRO_MEMDESC_VIDEO_RAM).
/// Returns the pointer and size via out parameters.
static bool memory_descriptor_for_flag(uint64_t flag, void **out_ptr, size_t *out_len) {
    for (unsigned i = 0; i < g_memory_descriptor_count; i++) {
        if (g_memory_descriptors[i].flags & flag) {
            if (out_ptr) *out_ptr = g_memory_descriptors[i].ptr;
            if (out_len) *out_len = g_memory_descriptors[i].len;
            return true;
        }
    }
    return false;
}

/// Exposed for LibretroBridge to query memory map descriptors.
extern "C" bool truchiemu_memory_map_has_flag(uint64_t flag) {
    return memory_descriptor_for_flag(flag, NULL, NULL);
}

/// Exposed for LibretroBridge to query memory map descriptor data.
extern "C" void *truchiemu_memory_map_data_for_flag(uint64_t flag, size_t *out_size) {
    void *ptr = NULL;
    if (memory_descriptor_for_flag(flag, &ptr, out_size)) {
        return ptr;
    }
    return NULL;
}

// Local struct definitions for interfaces not defined in libretro.h
// These are used by the core to determine which features are supported
struct retro_rumble_interface {
    bool (*set_rumble_state)(unsigned port, unsigned effect, uint16_t strength);
};

struct retro_sensor_interface {
    void (*set_sensor_state)(unsigned port, unsigned sensor_action, unsigned rate);
    void (*get_sensor_input)(unsigned port, unsigned id, float *value);
};

struct retro_led_interface {
    void (*set_led_state)(unsigned port, unsigned led, int16_t state);
};

struct retro_midi_interface {
    bool output_enabled;
    bool input_enabled;
    bool (*write)(uint8_t byte, uint32_t delta_time);
    bool (*read)(uint8_t *byte);
    bool (*flush)(void);
};

// Stub interface implementations (prevent crashes when cores try to use these features)
static bool bridge_set_rumble_state(unsigned port, unsigned effect, uint16_t strength) {
    // No-op: no hardware rumble support
    //bridge_log_printf(RETRO_LOG_DEBUG, "Rumble: port=%u effect=%u strength=%u (stub)", port, effect, strength);
    return false;
}



static void bridge_led_set_led_state(unsigned port, unsigned led, int16_t state) {
    // No-op: no LED support
}

static bool bridge_midi_write(uint8_t byte, uint32_t delta_time) {
    // No-op: no MIDI support
    return false;
}
static bool bridge_midi_read(uint8_t *byte) {
    // No-op: no MIDI support
    return false;
}
static bool bridge_midi_flush(void) {
    // No-op: no MIDI support
    return false;
}

uintptr_t bridge_get_proc_address(const char *sym) {
  if (!sym) return 0;
  static void *glHandle = NULL;
  if (!glHandle)
    glHandle = dlopen("/System/Library/Frameworks/OpenGL.framework/Versions/Current/OpenGL", RTLD_LAZY);
  uintptr_t res = (uintptr_t)dlsym(glHandle ? glHandle : RTLD_DEFAULT, sym);
  if (!res && sym[0] != '_') {
    char buf[256];
    snprintf(buf, sizeof(buf), "_%s", sym);
    res = (uintptr_t)dlsym(glHandle ? glHandle : RTLD_DEFAULT, buf);
  }
  return res;
}

uintptr_t bridge_get_current_framebuffer(void) {
  return (uintptr_t)g_hwFBO;
}

bool bridge_environment(unsigned cmd, void *data) {
  if (!g_instance) {
    bridge_log_printf(RETRO_LOG_DEBUG, "[Environment] cmd=%u (no instance, returning false)", cmd);
    return false;
  }
  bridge_log_printf(RETRO_LOG_DEBUG, "[Environment] cmd=%u", cmd);

  switch (cmd) {
  case RETRO_ENVIRONMENT_SET_ROTATION:
    if (data) g_currentRotation = *(const unsigned *)data;
    return true;

  case RETRO_ENVIRONMENT_GET_LOG_INTERFACE:
    if (data) ((struct retro_log_interface *)data)->log = bridge_log_printf;
    return true;

  case RETRO_ENVIRONMENT_GET_CAN_DUPE:
    if (data) *(unsigned char *)data = 1;
    return true;

    case RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY: {
        static char s_sysPath[1024];
        // Use dynamic path from SaveDirectoryManager
        NSString *path = [SaveDirectoryBridge libretroSystemDirectoryPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
        strncpy(s_sysPath, path.UTF8String, sizeof(s_sysPath) - 1);
        bridge_log_printf(RETRO_LOG_INFO, "[LibretroCore] GET_SYSTEM_DIRECTORY returning: %s", s_sysPath);
        if (data) *(const char **)data = s_sysPath;
        return true;
    }
    case RETRO_ENVIRONMENT_GET_SAVE_DIRECTORY: {
        static char s_savePath[1024];
        // Use dynamic path from SaveDirectoryManager
        NSString *path = [SaveDirectoryBridge libretroSaveDirectoryPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:path withIntermediateDirectories:YES attributes:nil error:nil];
        strncpy(s_savePath, path.UTF8String, sizeof(s_savePath) - 1);
        bridge_log_printf(RETRO_LOG_INFO, "[LibretroCore] GET_SAVE_DIRECTORY returning: %s", s_savePath);
        if (data) *(const char **)data = s_savePath;
        return true;
    }

  case RETRO_ENVIRONMENT_SET_PIXEL_FORMAT: {
    if (data) {
      enum retro_pixel_format fmt = *(enum retro_pixel_format *)data;
      const char *fmtName = "UNKNOWN";
      switch (fmt) {
        case RETRO_PIXEL_FORMAT_0RGB1555: fmtName = "0RGB1555"; break;
        case RETRO_PIXEL_FORMAT_XRGB8888: fmtName = "XRGB8888"; break;
        case RETRO_PIXEL_FORMAT_RGB565: fmtName = "RGB565"; break;
        default: fmtName = "UNKNOWN"; break;
      }
      bridge_log_printf(RETRO_LOG_INFO, "[LibretroCore] SET_PIXEL_FORMAT: %s (value %d)", fmtName, (int)fmt);
      if (g_instance) {[g_instance setPixelFormat:(int)fmt];
      }
    }
    return true;
  }

  case RETRO_ENVIRONMENT_GET_CORE_OPTIONS_VERSION:
    if (data) *(unsigned *)data = 2;
    return true;

  case RETRO_ENVIRONMENT_GET_LANGUAGE:
    if (data) *(unsigned *)data = g_selectedLanguage;
    return true;

	case RETRO_ENVIRONMENT_GET_VARIABLE: {
		struct retro_variable *var = (struct retro_variable *)data;
		if (var && var->key) {
			static std::unordered_map<std::string, std::string> s_varCache;

			if (g_optValues && g_optValues.count > 0) {
				NSString *keyStr = [NSString stringWithUTF8String:var->key];
				NSString *valStr = g_optValues[keyStr];
				if (valStr && valStr.length > 0) {
					s_varCache[var->key] = valStr.UTF8String;
					var->value = s_varCache[var->key].c_str();
					bridge_log_printf(RETRO_LOG_DEBUG, "[Option] %s = %s", var->key, var->value);
					return true;
				}
			}

			bridge_log_printf(RETRO_LOG_DEBUG, "[Option-Unset] %s (no override or user value found)", var->key);
			var->value = NULL;
		}
		return false;
	}
  case RETRO_ENVIRONMENT_SET_GEOMETRY:
    if (data && g_instance) {
      struct retro_game_geometry *geo = (struct retro_game_geometry *)data;
      g_instance->_avInfo.geometry = *geo;
    }
    return true;
  case RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS: {
    if (data) {
      parseInputDescriptors((const struct retro_input_descriptor *)data);
      bridge_log_printf(RETRO_LOG_DEBUG, "SET_INPUT_DESCRIPTORS called! Count: %lu", (unsigned long)g_inputDescriptors.count);
    }
    return true;
  }
case RETRO_ENVIRONMENT_SET_DISK_CONTROL_INTERFACE:
    return true;
  case RETRO_ENVIRONMENT_SET_VARIABLES: {
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_VARIABLES called!");
    return true;
  }
  case RETRO_ENVIRONMENT_SET_PERFORMANCE_LEVEL: {
    if (data) {
      unsigned level = *(unsigned *)data;
      bridge_log_printf(RETRO_LOG_DEBUG, "SET_PERFORMANCE_LEVEL called! Level: %u", level);
    }
    return true;
  }
  case RETRO_ENVIRONMENT_SET_CONTROLLER_INFO: {
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_CONTROLLER_INFO called!");
    return true;
  }
  case RETRO_ENVIRONMENT_SET_SERIALIZATION_QUIRKS:
  case RETRO_ENVIRONMENT_SET_CONTENT_INFO_OVERRIDE:
  case RETRO_ENVIRONMENT_SET_SUBSYSTEM_INFO: {
    return true;
  }
case RETRO_ENVIRONMENT_SET_KEYBOARD_CALLBACK: {
    struct retro_keyboard_callback *cb = (struct retro_keyboard_callback *)data;
    if (cb) {
        // Store the keyboard callback for event-based keyboard input
        // The callback will be invoked via bridge_keyboard_event()
        g_keyboard_callback = *cb;
        g_keyboard_callback_registered = YES;
        bridge_log_printf(RETRO_LOG_DEBUG, "Keyboard callback registered");
    }
    return true;
}
  case RETRO_ENVIRONMENT_GET_DISK_CONTROL_INTERFACE_VERSION:
    if (data) *(unsigned *)data = 1;
    return true;
  case RETRO_ENVIRONMENT_GET_PREFERRED_HW_RENDER: {
    // If the core is already hardware-aware, let it decide. 
    // Otherwise, suggest Core Profile for modern macOS support.
    if (data) {
        if (g_instance && g_instance->_hwRenderEnabled) {
            *(unsigned *)data = g_instance->_hw_callback.context_type;
        } else {
            *(unsigned *)data = RETRO_HW_CONTEXT_OPENGL_CORE;
        }
    }
    return true;
  }
case RETRO_ENVIRONMENT_SET_CORE_OPTIONS: {
    if (data) parseCoreOptionsV1((struct retro_core_options *)data);
    applyPersistedOverrides();
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_CORE_OPTIONS (v1) called! Options count: %lu", (unsigned long)g_optDefinitions.count);
    return true;
  }
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_INTL: {
    struct retro_core_options_intl *intl = (struct retro_core_options_intl *)data;
    if (intl) parseCoreOptionsV1(intl->us ? intl->us : intl->local);
    applyPersistedOverrides();
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_CORE_OPTIONS_INTL called!");
    return true;
  }
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2: {
    if (data) parseCoreOptionsV2((struct retro_core_options_v2 *)data);
    applyPersistedOverrides();
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_CORE_OPTIONS_V2 called! Options count: %lu", (unsigned long)g_optDefinitions.count);
    return true;
  }
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_V2_INTL: {
    struct retro_core_options_v2_intl *intl = (struct retro_core_options_v2_intl *)data;
    if (intl) parseCoreOptionsV2(intl->us ? intl->us : intl->local);
    applyPersistedOverrides();
    bridge_log_printf(RETRO_LOG_DEBUG, "SET_CORE_OPTIONS_V2_INTL called!");
    return true;
  }
  case RETRO_ENVIRONMENT_GET_GAME_INFO_EXT:
    return false;
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_DISPLAY:
  case RETRO_ENVIRONMENT_SET_CORE_OPTIONS_UPDATE_DISPLAY_CALLBACK:
    return true;
  case RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME:
    return true;
  case RETRO_ENVIRONMENT_SET_SYSTEM_AV_INFO:
    if (data && g_instance) {
      struct retro_system_av_info *info = (struct retro_system_av_info *)data;
      double fps = info->timing.fps;
      double sampleRate = info->timing.sample_rate;

      if (fps > 10.0 && fps < 120.0) {
        g_instance->_avInfo.timing.fps = fps;
      } else if (fps > 0.0) {
        g_instance->_avInfo.timing.fps = 60.0;
      } else {
        if (g_instance->_avInfo.timing.fps <= 0.0) g_instance->_avInfo.timing.fps = 60.0;
      }

      if (sampleRate > 8000.0 && sampleRate < 192000.0) {
        g_instance->_avInfo.timing.sample_rate = sampleRate;
      }
      g_instance->_avInfo.geometry = info->geometry;
    }
    return true;
	case RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE: {
		bool updated = g_variablesUpdated;
		if (updated) {
			g_variablesUpdated = NO;
			bridge_log_printf(RETRO_LOG_INFO, "[LibretroCore] GET_VARIABLE_UPDATE returning true (device port override trigger)");
		}
		if (data) *(bool *)data = updated;
		return true;
	}
  case RETRO_ENVIRONMENT_SET_HW_RENDER: {
    // PPSSPP's GL rendering goes through its own context + FBOs that don't
    // share with ours — the result is always a black frame.  Force it to use
    // the software fallback which sends pixel data directly to video_cb.
    if (g_coreCapabilities.isPSP) {
      bridge_log_printf(RETRO_LOG_INFO, "[PPSSPP] Rejecting HW render — forcing software renderer");
      return false;
    }
    struct retro_hw_render_callback *cb = (struct retro_hw_render_callback *)data;
    if (g_instance && cb) {
      [g_instance setupHWRender:cb];
      return true;
    }
    return false;
  }
case RETRO_ENVIRONMENT_GET_RUMBLE_INTERFACE: {
      if (data) {
        struct retro_rumble_interface *rumble = (struct retro_rumble_interface *)data;
        rumble->set_rumble_state = bridge_set_rumble_state;
        bridge_log_printf(RETRO_LOG_DEBUG, "Rumble interface provided to core");
        return true;
      }
      return false;
    }
    case RETRO_ENVIRONMENT_GET_SENSOR_INTERFACE: {
      // Disable sensor interface for Dolphin to prevent Wii crash
      // The core crashes in sensor handling for unknown reason
      bridge_log_printf(RETRO_LOG_DEBUG, "Sensor interface disabled (Dolphin workaround)");
      return false;
    }
    case RETRO_ENVIRONMENT_GET_LED_INTERFACE: {
      if (data) {
        struct retro_led_interface *led = (struct retro_led_interface *)data;
        led->set_led_state = bridge_led_set_led_state;
        bridge_log_printf(RETRO_LOG_DEBUG, "LED interface provided to core");
        return true;
      }
      return false;
    }
    case RETRO_ENVIRONMENT_GET_MIDI_INTERFACE: {
      if (data) {
        struct retro_midi_interface *midi = (struct retro_midi_interface *)data;
        midi->output_enabled = false;
        midi->input_enabled = false;
        midi->write = bridge_midi_write;
        midi->read = bridge_midi_read;
        midi->flush = bridge_midi_flush;
        bridge_log_printf(RETRO_LOG_DEBUG, "MIDI interface provided to core");
        return true;
      }
      return false;
    }
    case RETRO_ENVIRONMENT_GET_PERF_INTERFACE:
    case RETRO_ENVIRONMENT_GET_HW_RENDER_INTERFACE:
     case RETRO_ENVIRONMENT_SET_HW_RENDER_CONTEXT_NEGOTIATION_INTERFACE: {
       // This is used by some cores (like Mupen64Plus-Next) to negotiate context versions
       // Not all interfaces need to be fully implemented - some just need a positive response
       // Check core-specific override for hw_render_context_negotiation
       if (g_coreID && g_optValues && g_optValues.count > 0) {
         NSString *keyStr = [NSString stringWithUTF8String:"hw_render_context_negotiation"];
         NSString *valStr = g_optValues[keyStr];
         if (valStr && [valStr caseInsensitiveCompare:@"enabled"] == NSOrderedSame) {
           return true;
         }
       }
       // Default to false for safety (prevents crashes in cores like dosbox)
       return false;
     }
  case RETRO_ENVIRONMENT_GET_INPUT_BITMASKS:
    return false;
  case RETRO_ENVIRONMENT_SET_MEMORY_MAPS: {
      const struct retro_memory_map *map = (const struct retro_memory_map *)data;
      if (map && map->descriptors && map->num_descriptors > 0) {
          g_memory_descriptor_count = 0;
          unsigned maxDescs = map->num_descriptors < 64 ? map->num_descriptors : 64;
          for (unsigned i = 0; i < maxDescs; i++) {
              const struct retro_memory_descriptor *d = &map->descriptors[i];
              if (d->ptr == NULL && d->len == 0) break;
              g_memory_descriptors[i] = *d;
              g_memory_descriptor_count++;
              bridge_log_printf(RETRO_LOG_DEBUG,
                  "[MemoryMaps] desc[%u] flags=0x%llx ptr=%p start=%zu len=%zu addrspace=%s",
                  i, (unsigned long long)d->flags, d->ptr,
                  d->start, d->len, d->addrspace ? d->addrspace : "(null)");
          }
          bridge_log_printf(RETRO_LOG_INFO, "[MemoryMaps] Registered %u descriptors", g_memory_descriptor_count);
      }
      return true;
  }
  case RETRO_ENVIRONMENT_GET_AUDIO_VIDEO_ENABLE:
    if (data) *(int *)data = 3;
    return true;
  case RETRO_ENVIRONMENT_SET_SUPPORT_ACHIEVEMENTS:
    return true;
  default:
      bridge_log_printf(RETRO_LOG_DEBUG, "[Environment] Unknown cmd=%u (returning false)", cmd);
      return false;
  }
}

void bridge_video_refresh(const void *data, unsigned width, unsigned height, size_t pitch) {
  if (g_instance) {
    if (g_instance->_hwRenderEnabled && g_instance->_glContext)
      CGLSetCurrentContext(g_instance->_glContext);
    const void *finalData = data;
    int format = [g_instance pixelFormat];
    if (data == RETRO_HW_FRAME_BUFFER_VALID) {
      finalData =[g_instance readHWRenderedPixels:width height:height];
      pitch = width * 4;
      format = RETRO_PIXEL_FORMAT_XRGB8888;
    }[g_instance handleVideoData:finalData width:width height:height pitch:(int)pitch format:format];
  }
}

void bridge_audio_sample(int16_t left, int16_t right) {
    int16_t samples[2] = {left, right};
    if (g_instance) [g_instance handleAudioSamples:samples count:2];
}

size_t bridge_audio_sample_batch(const int16_t *data, size_t frames) {
    if (g_instance) [g_instance handleAudioSamples:data count:frames * 2];
    return frames;
}

static void bridge_handle_turbo(void) {
#ifdef XPC_SERVICE
    if (g_xpc_shm) {
        for (int p = 0; p < MAX_PLAYERS; p++) {
            for (int i = 0; i < 32; i++) {
                if (g_xpc_shm->turbo_active[p][i]) {
                    if (g_xpc_shm->turbo_counter[p][i] <= 0) {
                        g_xpc_shm->turbo_counter[p][i] = g_turbo_rate;
                        g_xpc_shm->turbo_state[p][i] = !g_xpc_shm->turbo_state[p][i];
                        int targetIdx = g_xpc_shm->turbo_fireButton[p][i];
                        if (targetIdx >= 0 && targetIdx < 32) {
                            g_xpc_shm->input_state[p][targetIdx] = g_xpc_shm->turbo_state[p][i] ? 1 : 0;
                        }
                    } else {
                        g_xpc_shm->turbo_counter[p][i]--;
                    }
                }
            }
        }
        return;
    }
#endif
    for (int p = 0; p < MAX_PLAYERS; p++) {
        for (int i = 0; i < 32; i++) {
            if (g_turbo_active[p][i]) {
                if (g_turbo_counter[p][i] <= 0) {
                    g_turbo_counter[p][i] = g_turbo_rate;
                    g_turbo_state[p][i] = !g_turbo_state[p][i];
                    int targetIdx = g_turbo_fireButton[p][i];
                    if (targetIdx >= 0 && targetIdx < 32) {
                        g_input_state[p][targetIdx] = g_turbo_state[p][i] ? 1 : 0;
                    }
                } else {
                    g_turbo_counter[p][i]--;
                }
            }
        }
    }
}

void bridge_input_poll(void) {
if (g_frame_poll_callback) g_frame_poll_callback();
bridge_handle_turbo();
}

int16_t bridge_input_state(unsigned port, unsigned device, unsigned index, unsigned id) {
    if (port >= MAX_PLAYERS) return 0;
#ifdef XPC_SERVICE
    if (g_xpc_shm) {
        if (device == RETRO_DEVICE_JOYPAD || (device >> 16) == (RETRO_DEVICE_JOYPAD + 1))
            return xpc_shm_get_input_state(g_xpc_shm, (int)port, id & 0x1F) ? 1 : 0;
        if (device == RETRO_DEVICE_ANALOG || (device >> 16) == (RETRO_DEVICE_ANALOG + 1)) {
            if (xpc_shm_get_analog_mouse_enabled(g_xpc_shm, (int)port) && index < 2) {
                return 0;
            }
            if (index < 2 && id < 2) {
                int16_t val = xpc_shm_get_analog_state(g_xpc_shm, (int)port, (int)index, (int)id);
                if (val != 0) return val;
                if (xpc_shm_get_input_state(g_xpc_shm, (int)port, (int)id)) return 1;
                return 0;
            }
            int16_t analogVal = xpc_shm_get_analog_button(g_xpc_shm, (int)port, id & 0x1F);
            if (analogVal != 0) return analogVal;
            return xpc_shm_get_input_state(g_xpc_shm, (int)port, id & 0x1F) ? 1 : 0;
        }
        if (device == RETRO_DEVICE_KEYBOARD || device == 0) {
            if (id < 512) return xpc_shm_get_keyboard_state(g_xpc_shm, id) ? 1 : 0;
            return 0;
        }
    if (device == RETRO_DEVICE_MOUSE) {
        switch (id) {
        case RETRO_DEVICE_ID_MOUSE_X:
            if (g_xpc_shm->mouse.absolute_position_override) return g_xpc_shm->mouse.absolute_x;
            return (int16_t)MAX(-32767, MIN(32767, (int32_t)g_xpc_shm->mouse.delta_x + g_xpc_shm->mouse.analog_mouse_delta_x));
        case RETRO_DEVICE_ID_MOUSE_Y:
            if (g_xpc_shm->mouse.absolute_position_override) return g_xpc_shm->mouse.absolute_y;
            return (int16_t)MAX(-32767, MIN(32767, (int32_t)g_xpc_shm->mouse.delta_y + g_xpc_shm->mouse.analog_mouse_delta_y));
            case RETRO_DEVICE_ID_MOUSE_LEFT: return (g_xpc_shm->mouse.buttons & 1) ? 1 : 0;
            case RETRO_DEVICE_ID_MOUSE_RIGHT: return (g_xpc_shm->mouse.buttons & 2) ? 1 : 0;
            case RETRO_DEVICE_ID_MOUSE_MIDDLE: return (g_xpc_shm->mouse.buttons & 4) ? 1 : 0;
            case RETRO_DEVICE_ID_MOUSE_WHEELUP: {
                int16_t w = g_xpc_shm->mouse.wheel_delta;
                g_xpc_shm->mouse.wheel_delta = 0;
                return (w > 0) ? 1 : 0;
            }
            case RETRO_DEVICE_ID_MOUSE_WHEELDOWN: {
                int16_t w = g_xpc_shm->mouse.wheel_delta;
                g_xpc_shm->mouse.wheel_delta = 0;
                return (w < 0) ? 1 : 0;
            }
            default: return 0;
            }
        }
        if (device == RETRO_DEVICE_POINTER) {
            switch (id) {
            case RETRO_DEVICE_ID_POINTER_X: return g_xpc_shm->pointer.pointer_x;
            case RETRO_DEVICE_ID_POINTER_Y: return g_xpc_shm->pointer.pointer_y;
            case RETRO_DEVICE_ID_POINTER_PRESSED: return g_xpc_shm->pointer.pointer_pressed ? 1 : 0;
            default: return 0;
            }
        }
        return 0;
    }
#endif
    if (device == RETRO_DEVICE_JOYPAD || (device >> 16) == (RETRO_DEVICE_JOYPAD + 1))
        return g_input_state[port][id & 0x1F] ? 1 : 0;
    if (device == RETRO_DEVICE_ANALOG) {
        if (g_analog_as_mouse_enabled[port] && index < 2) {
            return 0;
        }
        if (index < 2 && id < 2) {
            int16_t val = g_analog_state[port][index][id];
            if (val != 0)
                return val;
            if (g_input_state[port][id] != 0)
                return 1;
            return 0;
        }
        // Handle analog button values (L2/R2 triggers) for cores like Flycast
        // that query analog trigger pressure via RETRO_DEVICE_ANALOG with index=2
        int16_t analogVal = g_analog_button_state[port][id & 0x1F];
        if (analogVal != 0)
            return analogVal;
        return g_input_state[port][id & 0x1F] ? 1 : 0;
    }

    // RETRO_DEVICE_KEYBOARD - raw keycode polling
    if (device == RETRO_DEVICE_KEYBOARD || device == 0) {
        if (id < 512) {
            return g_keyboard_state[id] ? 1 : 0;
        }
        return 0;
    }

    // RETRO_DEVICE_MOUSE - relative mouse movement + buttons (or absolute when override active)
    if (device == RETRO_DEVICE_MOUSE) {
        switch (id) {
        case RETRO_DEVICE_ID_MOUSE_X:
            if (g_mouse_state.absolute_position_override) return g_mouse_state.absolute_x;
            return (int16_t)MAX(-32767, MIN(32767, (int32_t)g_mouse_state.delta_x + g_mouse_state.analog_mouse_delta_x));
        case RETRO_DEVICE_ID_MOUSE_Y:
            if (g_mouse_state.absolute_position_override) return g_mouse_state.absolute_y;
            return (int16_t)MAX(-32767, MIN(32767, (int32_t)g_mouse_state.delta_y + g_mouse_state.analog_mouse_delta_y));
        case RETRO_DEVICE_ID_MOUSE_LEFT: return (g_mouse_state.buttons & 1) ? 1 : 0;
        case RETRO_DEVICE_ID_MOUSE_RIGHT: return (g_mouse_state.buttons & 2) ? 1 : 0;
        case RETRO_DEVICE_ID_MOUSE_MIDDLE: return (g_mouse_state.buttons & 4) ? 1 : 0;
        case RETRO_DEVICE_ID_MOUSE_WHEELUP: {
            int16_t w = g_mouse_state.wheel_delta;
            g_mouse_state.wheel_delta = 0;
            return (w > 0) ? 1 : 0;
        }
        case RETRO_DEVICE_ID_MOUSE_WHEELDOWN: {
            int16_t w = g_mouse_state.wheel_delta;
            g_mouse_state.wheel_delta = 0;
            return (w < 0) ? 1 : 0;
        }
        default: return 0;
        }
    }

    // RETRO_DEVICE_POINTER - absolute pointer position
    if (device == RETRO_DEVICE_POINTER) {
        switch (id) {
        case RETRO_DEVICE_ID_POINTER_X: return g_pointer_x;
        case RETRO_DEVICE_ID_POINTER_Y: return g_pointer_y;
        case RETRO_DEVICE_ID_POINTER_PRESSED: return g_pointer_pressed ? 1 : 0;
        default: return 0;
        }
    }
    return 0;
}

void bridge_keyboard_event(bool down, unsigned keycode, uint32_t character, uint32_t mod, unsigned device) {
    if (g_keyboard_callback_registered && g_keyboard_callback.callback) {
        g_keyboard_callback.callback(down, keycode, character, mod, device);
    }
    if (keycode < 512) {
        g_keyboard_state[keycode] = down ? YES : NO;
    }
}

void bridge_reset_keyboard_callback(void) {
    g_keyboard_callback_registered = NO;
    g_keyboard_callback.callback = NULL;
}
