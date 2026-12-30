#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct gr_context gr_context;
typedef struct gr_window gr_window;
typedef struct gr_target gr_target;

// window may be NULL for offscreen only
gr_context* gr_create(gr_window* window);
void gr_destroy(gr_context* ctx);
const char* gr_driver_name(const gr_context* ctx);
const char* gr_device_name(const gr_context* ctx);
int gr_error_count(const gr_context* ctx);

gr_target* gr_target_create(gr_context* ctx, uint32_t width, uint32_t height);
void gr_target_destroy(gr_target* target);
gr_target* gr_acquire(gr_context* ctx);
int gr_present(gr_context* ctx);
void gr_target_size(const gr_target* target, uint32_t* width, uint32_t* height);

// advance widths in ems of ASCII 32 to 126, regular then bold
void gr_font_advances(float* out);

void gr_wait_idle(gr_context* ctx);
// writes width * height * 4 bytes, BGRA
int gr_read(gr_context* ctx, gr_target* target, uint8_t* out);

// The scene renderer. Shaders are SPIR-V in the order of gr_shader_id.
typedef struct gr_scene gr_scene;

typedef struct gr_shader {
    const void* code;
    size_t size;
} gr_shader;

enum gr_shader_id {
    GR_SCENE_VERT, GR_SCENE_FRAG, GR_SHADOW_VERT, GR_SKY_FRAG, GR_BOARD_VERT, GR_BOARD_FRAG, GR_FULLSCREEN_VERT,
    GR_SSAO_FRAG, GR_SSAO_BLUR_FRAG, GR_BLOOM_DOWN_FRAG, GR_BLOOM_UP_FRAG, GR_COMPOSITE_FRAG, GR_TREE_VERT, GR_LEAF_FRAG, GR_LEAF_SHADOW_FRAG,
    GR_BARK_FRAG, GR_MEADOW_VERT, GR_MEADOW_FRAG, GR_PREFILTER_COMP,
    GR_BRDF_COMP, GR_SKY_COMP,
    GR_CLOUDS_COMP, GR_SHADER_COUNT
};

typedef struct gr_batch {
    uint32_t mesh, first, count; // instances
} gr_batch;

// front: over the world; top: over the other boards too, untested; world: depth tested against it
enum gr_board_depth { GR_BOARD_FRONT, GR_BOARD_TOP, GR_BOARD_WORLD };

typedef struct gr_board {
    float model[16];
    float size[2];         // in the pixels of its quads
    uint32_t first, count; // quads
    uint32_t depth;        // gr_board_depth
} gr_board;

typedef struct gr_quad {
    float rect[4], uv[4], color[4], params[4]; // see shaders/board.frag
} gr_quad;

typedef struct gr_frame {
    const void* instances; // 112 bytes each: model, color, metallic, roughness, emissive, pattern, paint, padding
    uint32_t instance_count;
    const gr_batch* batches;
    // batches before shadow_batches cast shadows, before opaque_batches are solid, the rest blend
    uint32_t shadow_batches, opaque_batches, batch_count;
    // the UI's batches follow the world's: solid ones under the boards, then solid ones over them
    // those from placed_batch to panel_batch belong to panels in the world, and are hidden as it is
    uint32_t placed_batch, panel_batch, pointer_batch;
    const gr_board* boards;
    uint32_t board_count;
    const gr_quad* quads;
    uint32_t quad_count;
    int shadows;
    float sun[3], moon[3]; // unit directions towards them
    float hour;            // 0 to 24; a jump refreshes the sky and shadows at once
    float focus[3];
    float time;
    float exposure;
    float lights[8][8]; // position, radius, color, unused
    const uint32_t* paint; // the paint buffer, see src/game/paint.zig
    uint32_t paint_count;
    float grid[4]; // of the light grid: corner, and 1 + its lamps, 0 for no grid
    uint32_t grid_version; // the texels are uploaded when it changes
    const uint8_t* grid_texels[3]; // sky (2 bytes a cell), then two of lamps (4 bytes a cell)
    // further batches that only cast into the near shadow map
    const gr_batch* casters;
    uint32_t caster_count;
} gr_frame;

typedef struct gr_view_constants {
    float view_proj[16];
    float world_from_view[16];
    float view_from_world[16];
    float tangents[4]; // left, right, up, down
} gr_view_constants;

gr_scene* gr_scene_create(gr_context* ctx, const gr_shader* shaders, uint32_t count);
void gr_scene_destroy(gr_scene* scene);
// meshes are numbered in the order they are added; vertices are 8 floats
int gr_scene_add_mesh(gr_scene* scene, const void* vertices, uint32_t vertex_count, const uint32_t* indices,
                      uint32_t index_count, uint32_t flags);
// Overwrites the vertices of a previously added mesh in place (same topology / vertex_count).
int gr_scene_update_vertices(gr_scene* scene, uint32_t mesh, const void* vertices, uint32_t vertex_count);
// One layer of the plants' cut-out atlas with all its mips, largest first: colour (sRGB) and detail, 512 px RGBA.
int gr_scene_set_foliage(gr_scene* scene, uint32_t layer, const uint8_t* color, const uint8_t* detail);
// the heightfield, 8 bytes a sample, once before the first frame; see src/terrain.zig
int gr_scene_set_land(gr_scene* scene, const void* samples, uint32_t count);
// The scenery that stands still, drawn into shadow maps of the whole land as the light moves. After set_land.
int gr_scene_static_casters(gr_scene* scene, const void* instances, uint32_t instance_count, const gr_batch* batches,
                            uint32_t batch_count);
// forgets the meshes numbered mesh_count and above; not between prepare and the last draw
void gr_scene_truncate(gr_scene* scene, uint32_t mesh_count);
// once per frame before its views
int gr_scene_prepare(gr_scene* scene, const gr_frame* frame);
int gr_scene_draw(gr_scene* scene, gr_target* target, const gr_view_constants* view, int ssao, int bloom, int vignette, int msaa);
// single-submission prepare + shadow + N views (per-eye Screen & UBO, 1 vkQueueSubmit)
int gr_scene_render(gr_scene* scene, const gr_frame* frame, gr_target* const* targets, const gr_view_constants* views,
                    uint32_t view_count, int ssao, int bloom, int vignette, int msaa);
// milliseconds of the latest frame the GPU has finished
void gr_scene_gpu_time(gr_scene* scene, float* shadow_ms, float* views_ms, float* part_ms);

#ifdef __cplusplus
}
#endif
