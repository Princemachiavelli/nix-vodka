/*
 * Bona fide Xbox Series D3D12.X synthetic test title for VODKA.
 *
 * Executed via `vodka.exe run --execute xbox_d3d12x_demo.exe`:
 *   1. Imports D3D12XboxCreateDevice & D3D12SerializeRootSignature from
 *      d3d12_xs.dll (bound by VODKA's larp-hle).
 *   2. Loads real Xbox Series RDNA2/GFX10 DXBC shader containers
 *      (xbox_vs_fullscreen.dxbc + xbox_ps_solid.dxbc).
 *   3. Creates an ID3D12PipelineState from those Xbox RDNA2 shaders — VODKA
 *      translates them live to DXIL and compiles host D3D12/Vulkan PSOs.
 *   4. On every frame, clears the RTV to BLACK (0, 0, 0, 1), then draws a
 *      fullscreen triangle with the translated Xbox RDNA2 VS + PS passing
 *      RGBA via 32-bit root constants (magenta for frames 0..9, cyan for
 *      frames 10..19) and presents via ID3D12CommandQueue::PresentX.
 *
 * Clearing to black before DrawInstanced proves the magenta/cyan pixels on
 * VODKA's window were genuinely shaded by the translated Xbox RDNA2 shaders.
 */

#define WIN32_LEAN_AND_MEAN
#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

/* Imported from d3d12_xs.dll (HLE-bound by VODKA's larp-hle::modules::d3d12x) */
typedef struct {
    uint32_t Version;
    uint32_t Flags;
    uint32_t GraphicsScratchMemorySizeBytes;
    uint32_t GraphicsConstantBufferSizeBytes;
    uint32_t ComputeScratchMemorySizeBytes;
    uint32_t ComputeConstantBufferSizeBytes;
} D3D12XBOX_CREATE_DEVICE_PARAMETERS;

__declspec(dllimport) HRESULT WINAPI D3D12XboxCreateDevice(
    IUnknown *pAdapter,
    const D3D12XBOX_CREATE_DEVICE_PARAMETERS *pParameters,
    REFIID riid,
    void **ppDevice);

/* Matches crates/larp-gpu/src/queue.rs::Plane (72 bytes) */
typedef struct {
    uint64_t Token;
    uint32_t ResourceCount;
    uint32_t _pad0;
    ID3D12Resource **ppResources;
    const void *pSourceRect;
    const void *pPlacementRect;
    uint32_t ColorSpace;
    uint32_t _rest[7];
} D3D12XBOX_PRESENT_PLANE_PARAMETERS;

/* Slot 30 (offset 0xf0) on ID3D12CommandQueue (older/standard Xbox layout) */
typedef HRESULT (WINAPI *PFN_PresentX)(
    ID3D12CommandQueue *This,
    UINT PlaneCount,
    const D3D12XBOX_PRESENT_PLANE_PARAMETERS *pPlaneParameters,
    const void *pPresentParameters);

static HRESULT call_present_x(
    ID3D12CommandQueue *queue,
    UINT plane_count,
    const D3D12XBOX_PRESENT_PLANE_PARAMETERS *planes,
    const void *params)
{
    void **vtable = *(void ***)queue;
    PFN_PresentX fn = (PFN_PresentX)vtable[30];
    return fn(queue, plane_count, planes, params);
}

static void die_hr(const char *what, HRESULT hr)
{
    fprintf(stderr, "XBOX_D3D12X_DEMO_ERROR: %s failed (hr=0x%08lx)\n",
            what, (unsigned long)hr);
    fflush(stderr);
    ExitProcess(1);
}

static unsigned char *read_file_all(const char *path, size_t *out_len)
{
    FILE *f = fopen(path, "rb");
    if (!f) {
        fprintf(stderr, "XBOX_D3D12X_DEMO_ERROR: cannot open %s\n", path);
        fflush(stderr);
        ExitProcess(1);
    }
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) {
        fprintf(stderr, "XBOX_D3D12X_DEMO_ERROR: empty file %s\n", path);
        fflush(stderr);
        ExitProcess(1);
    }
    unsigned char *buf = (unsigned char *)malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        fprintf(stderr, "XBOX_D3D12X_DEMO_ERROR: failed reading %s\n", path);
        fflush(stderr);
        ExitProcess(1);
    }
    fclose(f);
    *out_len = (size_t)sz;
    return buf;
}

static void write_marker(const char *path, const char *text)
{
    if (!path)
        return;
    FILE *f = fopen(path, "wb");
    if (f) {
        fputs(text, f);
        fclose(f);
    }
}

static void wait_for_file(const char *path, int max_ms)
{
    if (!path)
        return;
    for (int elapsed = 0; elapsed < max_ms; elapsed += 50) {
        DWORD attr = GetFileAttributesA(path);
        if (attr != INVALID_FILE_ATTRIBUTES)
            return;
        Sleep(50);
    }
}

int main(int argc, char **argv)
{
    const char *vs_path = NULL;
    const char *ps_path = NULL;
    const char *ready1 = NULL;
    const char *ack1 = NULL;
    const char *ready2 = NULL;
    const char *ack2 = NULL;
    const char *done_path = NULL;

    for (int i = 1; i + 1 < argc; i++) {
        if (strcmp(argv[i], "--vs") == 0) vs_path = argv[++i];
        else if (strcmp(argv[i], "--ps") == 0) ps_path = argv[++i];
        else if (strcmp(argv[i], "--ready1") == 0) ready1 = argv[++i];
        else if (strcmp(argv[i], "--ack1") == 0) ack1 = argv[++i];
        else if (strcmp(argv[i], "--ready2") == 0) ready2 = argv[++i];
        else if (strcmp(argv[i], "--ack2") == 0) ack2 = argv[++i];
        else if (strcmp(argv[i], "--done") == 0) done_path = argv[++i];
    }

    if (!vs_path || !ps_path) {
        fprintf(stderr, "XBOX_D3D12X_DEMO_ERROR: --vs and --ps are required\n");
        return 2;
    }

    size_t vs_len = 0, ps_len = 0;
    unsigned char *vs_bytes = read_file_all(vs_path, &vs_len);
    unsigned char *ps_bytes = read_file_all(ps_path, &ps_len);

    /* 1. Create Xbox D3D12.X device via VODKA HLE (version 2.4 = 0x00020004) */
    D3D12XBOX_CREATE_DEVICE_PARAMETERS dev_params = {0};
    dev_params.Version = 0x00020004;

    ID3D12Device *device = NULL;
    HRESULT hr = D3D12XboxCreateDevice(NULL, &dev_params, &IID_ID3D12Device, (void **)&device);
    if (FAILED(hr) || !device)
        die_hr("D3D12XboxCreateDevice", hr);

    /* 2. Command queue */
    D3D12_COMMAND_QUEUE_DESC qdesc = {0};
    qdesc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    ID3D12CommandQueue *queue = NULL;
    hr = ID3D12Device_CreateCommandQueue(device, &qdesc, &IID_ID3D12CommandQueue, (void **)&queue);
    if (FAILED(hr))
        die_hr("CreateCommandQueue", hr);

    /* 3. Root signature: 4x 32-bit root constants at b0 (s0..s3 in PS) */
    D3D12_ROOT_PARAMETER rparam = {0};
    rparam.ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
    rparam.Constants.ShaderRegister = 0;
    rparam.Constants.RegisterSpace = 0;
    rparam.Constants.Num32BitValues = 4;
    rparam.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;

    D3D12_ROOT_SIGNATURE_DESC rsdesc = {0};
    rsdesc.NumParameters = 1;
    rsdesc.pParameters = &rparam;
    rsdesc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;

    ID3DBlob *rs_blob = NULL;
    ID3DBlob *rs_err = NULL;
    hr = D3D12SerializeRootSignature(&rsdesc, D3D_ROOT_SIGNATURE_VERSION_1, &rs_blob, &rs_err);
    if (FAILED(hr))
        die_hr("D3D12SerializeRootSignature", hr);

    ID3D12RootSignature *root_sig = NULL;
    hr = ID3D12Device_CreateRootSignature(
        device, 0,
        ID3D10Blob_GetBufferPointer(rs_blob),
        ID3D10Blob_GetBufferSize(rs_blob),
        &IID_ID3D12RootSignature,
        (void **)&root_sig);
    if (FAILED(hr))
        die_hr("CreateRootSignature", hr);

    /* 4. Graphics PSO with bona fide Xbox Series RDNA2 VS + PS containers */
    D3D12_GRAPHICS_PIPELINE_STATE_DESC pso_desc = {0};
    pso_desc.pRootSignature = root_sig;
    pso_desc.VS.pShaderBytecode = vs_bytes;
    pso_desc.VS.BytecodeLength = vs_len;
    pso_desc.PS.pShaderBytecode = ps_bytes;
    pso_desc.PS.BytecodeLength = ps_len;
    pso_desc.BlendState.RenderTarget[0].RenderTargetWriteMask = D3D12_COLOR_WRITE_ENABLE_ALL;
    pso_desc.SampleMask = 0xFFFFFFFFu;
    pso_desc.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
    pso_desc.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
    pso_desc.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
    pso_desc.NumRenderTargets = 1;
    pso_desc.RTVFormats[0] = DXGI_FORMAT_R8G8B8A8_UNORM;
    pso_desc.SampleDesc.Count = 1;

    ID3D12PipelineState *pso = NULL;
    hr = ID3D12Device_CreateGraphicsPipelineState(
        device, &pso_desc, &IID_ID3D12PipelineState, (void **)&pso);
    if (FAILED(hr))
        die_hr("CreateGraphicsPipelineState(Xbox RDNA2 VS+PS)", hr);

    /* 5. Committed Render Target Texture (640x480 R8G8B8A8_UNORM) */
    const UINT W = 640, H = 480;
    D3D12_HEAP_PROPERTIES heap_props = {0};
    heap_props.Type = D3D12_HEAP_TYPE_DEFAULT;

    D3D12_RESOURCE_DESC rt_desc = {0};
    rt_desc.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    rt_desc.Width = W;
    rt_desc.Height = H;
    rt_desc.DepthOrArraySize = 1;
    rt_desc.MipLevels = 1;
    rt_desc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    rt_desc.SampleDesc.Count = 1;
    rt_desc.Layout = D3D12_TEXTURE_LAYOUT_UNKNOWN;
    rt_desc.Flags = D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;

    D3D12_CLEAR_VALUE clear_val = {0};
    clear_val.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    clear_val.Color[3] = 1.0f;

    ID3D12Resource *rt = NULL;
    hr = ID3D12Device_CreateCommittedResource(
        device, &heap_props, D3D12_HEAP_FLAG_NONE, &rt_desc,
        D3D12_RESOURCE_STATE_COMMON, &clear_val,
        &IID_ID3D12Resource, (void **)&rt);
    if (FAILED(hr))
        die_hr("CreateCommittedResource(RT)", hr);

    D3D12_DESCRIPTOR_HEAP_DESC rtv_hdesc = {0};
    rtv_hdesc.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    rtv_hdesc.NumDescriptors = 1;
    ID3D12DescriptorHeap *rtv_heap = NULL;
    hr = ID3D12Device_CreateDescriptorHeap(
        device, &rtv_hdesc, &IID_ID3D12DescriptorHeap, (void **)&rtv_heap);
    if (FAILED(hr))
        die_hr("CreateDescriptorHeap(RTV)", hr);

    D3D12_CPU_DESCRIPTOR_HANDLE rtv =
        ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(rtv_heap);
    ID3D12Device_CreateRenderTargetView(device, rt, NULL, rtv);

    /* 6. Command allocator, list, and fence */
    ID3D12CommandAllocator *alloc = NULL;
    hr = ID3D12Device_CreateCommandAllocator(
        device, D3D12_COMMAND_LIST_TYPE_DIRECT,
        &IID_ID3D12CommandAllocator, (void **)&alloc);
    if (FAILED(hr))
        die_hr("CreateCommandAllocator", hr);

    ID3D12GraphicsCommandList *cmd = NULL;
    hr = ID3D12Device_CreateCommandList(
        device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT, alloc, pso,
        &IID_ID3D12GraphicsCommandList, (void **)&cmd);
    if (FAILED(hr))
        die_hr("CreateCommandList", hr);
    ID3D12GraphicsCommandList_Close(cmd);

    ID3D12Fence *fence = NULL;
    hr = ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence);
    if (FAILED(hr))
        die_hr("CreateFence", hr);
    HANDLE fence_event = CreateEventA(NULL, FALSE, FALSE, NULL);
    UINT64 fence_val = 0;

    D3D12_VIEWPORT vp = { 0.0f, 0.0f, (float)W, (float)H, 0.0f, 1.0f };
    D3D12_RECT scissor = { 0, 0, (LONG)W, (LONG)H };
    const float black[4] = { 0.0f, 0.0f, 0.0f, 1.0f };
    const float magenta[4] = { 1.0f, 0.0f, 1.0f, 1.0f };
    const float cyan[4] = { 0.0f, 1.0f, 1.0f, 1.0f };

    /* 7. Render 20 frames (0..9 magenta, 10..19 cyan) using Xbox RDNA2 VS + PS */
    for (int frame = 0; frame < 20; frame++) {
        hr = ID3D12CommandAllocator_Reset(alloc);
        if (FAILED(hr)) die_hr("CommandAllocator::Reset", hr);
        hr = ID3D12GraphicsCommandList_Reset(cmd, alloc, pso);
        if (FAILED(hr)) die_hr("CommandList::Reset", hr);

        D3D12_RESOURCE_BARRIER to_rt = {0};
        to_rt.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        to_rt.Transition.pResource = rt;
        to_rt.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        to_rt.Transition.StateBefore = D3D12_RESOURCE_STATE_COMMON;
        to_rt.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
        ID3D12GraphicsCommandList_ResourceBarrier(cmd, 1, &to_rt);

        /* Clear to BLACK first — only the Xbox RDNA2 shaders write magenta/cyan! */
        ID3D12GraphicsCommandList_ClearRenderTargetView(cmd, rtv, black, 0, NULL);
        ID3D12GraphicsCommandList_OMSetRenderTargets(cmd, 1, &rtv, FALSE, NULL);
        ID3D12GraphicsCommandList_RSSetViewports(cmd, 1, &vp);
        ID3D12GraphicsCommandList_RSSetScissorRects(cmd, 1, &scissor);
        ID3D12GraphicsCommandList_SetGraphicsRootSignature(cmd, root_sig);
        ID3D12GraphicsCommandList_SetPipelineState(cmd, pso);
        ID3D12GraphicsCommandList_IASetPrimitiveTopology(cmd, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);

        const float *color = (frame < 10) ? magenta : cyan;
        ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cmd, 0, 4, color, 0);
        ID3D12GraphicsCommandList_DrawInstanced(cmd, 3, 1, 0, 0);

        D3D12_RESOURCE_BARRIER to_present = to_rt;
        to_present.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
        to_present.Transition.StateAfter = D3D12_RESOURCE_STATE_COMMON;
        ID3D12GraphicsCommandList_ResourceBarrier(cmd, 1, &to_present);

        hr = ID3D12GraphicsCommandList_Close(cmd);
        if (FAILED(hr)) die_hr("CommandList::Close", hr);

        ID3D12CommandList *lists[1] = { (ID3D12CommandList *)cmd };
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);

        ID3D12Resource *plane_res[1] = { rt };
        D3D12XBOX_PRESENT_PLANE_PARAMETERS plane = {0};
        plane.Token = (uint64_t)(frame + 1);
        plane.ResourceCount = 1;
        plane.ppResources = plane_res;
        hr = call_present_x(queue, 1, &plane, NULL);
        if (FAILED(hr)) die_hr("PresentX", hr);

        fence_val++;
        hr = ID3D12CommandQueue_Signal(queue, fence, fence_val);
        if (FAILED(hr)) die_hr("Queue::Signal", hr);
        if (ID3D12Fence_GetCompletedValue(fence) < fence_val) {
            ID3D12Fence_SetEventOnCompletion(fence, fence_val, fence_event);
            WaitForSingleObject(fence_event, 30000);
        }

        if (frame == 4 && ready1) {
            write_marker(ready1, "magenta\n");
            wait_for_file(ack1, 60000);
        } else if (frame == 14 && ready2) {
            write_marker(ready2, "cyan\n");
            wait_for_file(ack2, 60000);
        } else {
            Sleep(30);
        }
    }

    write_marker(done_path, "XBOX_D3D12X_DEMO_OK frames=20\n");
    printf("XBOX_D3D12X_DEMO_OK frames=20\n");
    fflush(stdout);
    ExitProcess(0);
}
