#define COBJMACROS
#define WIDL_C_INLINE_WRAPPERS
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <initguid.h>
#include <d3d12.h>
#include <dxgi1_4.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static void die(const char *msg, HRESULT hr) {
    fprintf(stderr, "D3D12_DEMO_ERROR: %s (hr=0x%08lx)\n", msg, (unsigned long)hr);
    fflush(stderr);
    ExitProcess(1);
}

static unsigned char *read_file_all(const char *path, size_t *out_len) {
    FILE *f = fopen(path, "rb");
    if (!f) die("failed to open shader file", E_FAIL);
    fseek(f, 0, SEEK_END);
    long sz = ftell(f);
    fseek(f, 0, SEEK_SET);
    if (sz <= 0) die("empty shader file", E_FAIL);
    unsigned char *buf = (unsigned char *)malloc((size_t)sz);
    if (!buf || fread(buf, 1, (size_t)sz, f) != (size_t)sz) {
        die("failed reading shader file", E_FAIL);
    }
    fclose(f);
    *out_len = (size_t)sz;
    return buf;
}

static void scan_vsh5_dir(
    const char *dir,
    unsigned char **vs_out, size_t *vs_len,
    unsigned char **ps_out, size_t *ps_len)
{
    char pattern[1024];
    snprintf(pattern, sizeof(pattern), "%s\\*", dir);
    WIN32_FIND_DATAA fd;
    HANDLE h = FindFirstFileA(pattern, &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (strcmp(fd.cFileName, ".") == 0 || strcmp(fd.cFileName, "..") == 0) continue;
        char full[1024];
        snprintf(full, sizeof(full), "%s\\%s", dir, fd.cFileName);
        if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
            scan_vsh5_dir(full, vs_out, vs_len, ps_out, ps_len);
        } else {
            FILE *f = fopen(full, "rb");
            if (!f) continue;
            fseek(f, 0, SEEK_END);
            long sz = ftell(f);
            fseek(f, 0, SEEK_SET);
            if (sz >= 28 && sz < 4 * 1024 * 1024) {
                unsigned char *buf = (unsigned char *)malloc((size_t)sz);
                if (buf && fread(buf, 1, (size_t)sz, f) == (size_t)sz) {
                    for (size_t i = 0; i + 16 <= (size_t)sz; i++) {
                        if (buf[i] == 'V' && buf[i + 1] == 'S' && buf[i + 2] == 'H' && buf[i + 3] == '5') {
                            uint32_t stage = 0, dlen = 0;
                            memcpy(&stage, buf + i + 4, 4);
                            memcpy(&dlen, buf + i + 8, 4);
                            if (dlen >= 32 && i + 12 + dlen <= (size_t)sz &&
                                memcmp(buf + i + 12, "DXBC", 4) == 0) {
                                if (stage == 4 && !*vs_out) {
                                    *vs_out = (unsigned char *)malloc(dlen);
                                    memcpy(*vs_out, buf + i + 12, dlen);
                                    *vs_len = dlen;
                                } else if (stage == 5 && !*ps_out) {
                                    *ps_out = (unsigned char *)malloc(dlen);
                                    memcpy(*ps_out, buf + i + 12, dlen);
                                    *ps_len = dlen;
                                }
                            }
                            break;
                        }
                    }
                }
                free(buf);
            }
            fclose(f);
        }
    } while (FindNextFileA(h, &fd));
    FindClose(h);
}

static LRESULT CALLBACK wnd_proc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    if (msg == WM_DESTROY) {
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcA(hwnd, msg, wp, lp);
}

static void write_file_str(const char *path, const char *text) {
    if (!path || !*path) return;
    FILE *f = fopen(path, "wb");
    if (f) {
        fputs(text, f);
        fclose(f);
    }
}

static void wait_for_file_or_ms(const char *path, DWORD max_ms) {
    if (!path || !*path) {
        Sleep(max_ms);
        return;
    }
    DWORD start = GetTickCount();
    while (GetTickCount() - start < max_ms) {
        DWORD attr = GetFileAttributesA(path);
        if (attr != INVALID_FILE_ATTRIBUTES) {
            return;
        }
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }
        Sleep(50);
    }
}

int main(int argc, char **argv) {
    const char *ready1 = NULL;
    const char *ack1 = NULL;
    const char *ready2 = NULL;
    const char *ack2 = NULL;
    const char *done_path = NULL;
    const char *vs_dxil_path = NULL;
    const char *ps_dxil_path = NULL;
    const char *shader_cache_dir = NULL;

    for (int i = 1; i + 1 < argc; i++) {
        if (strcmp(argv[i], "--ready1") == 0) ready1 = argv[++i];
        else if (strcmp(argv[i], "--ack1") == 0) ack1 = argv[++i];
        else if (strcmp(argv[i], "--ready2") == 0) ready2 = argv[++i];
        else if (strcmp(argv[i], "--ack2") == 0) ack2 = argv[++i];
        else if (strcmp(argv[i], "--done") == 0) done_path = argv[++i];
        else if (strcmp(argv[i], "--vs-dxil") == 0) vs_dxil_path = argv[++i];
        else if (strcmp(argv[i], "--ps-dxil") == 0) ps_dxil_path = argv[++i];
        else if (strcmp(argv[i], "--shader-cache") == 0) shader_cache_dir = argv[++i];
    }

    int use_xbox_shaders = (shader_cache_dir != NULL) || (vs_dxil_path != NULL && ps_dxil_path != NULL);
    unsigned char *vs_bytes = NULL;
    unsigned char *ps_bytes = NULL;
    size_t vs_len = 0;
    size_t ps_len = 0;
    if (shader_cache_dir != NULL) {
        scan_vsh5_dir(shader_cache_dir, &vs_bytes, &vs_len, &ps_bytes, &ps_len);
        if (!vs_bytes || !ps_bytes) {
            die("failed to locate VODKA VSH5 VS+PS entries in shader cache", E_FAIL);
        }
    } else if (vs_dxil_path != NULL && ps_dxil_path != NULL) {
        vs_bytes = read_file_all(vs_dxil_path, &vs_len);
        ps_bytes = read_file_all(ps_dxil_path, &ps_len);
    }

    const UINT width = 400;
    const UINT height = 300;
    HINSTANCE hinst = GetModuleHandleA(NULL);

    WNDCLASSA wc;
    memset(&wc, 0, sizeof(wc));
    wc.lpfnWndProc = wnd_proc;
    wc.hInstance = hinst;
    wc.lpszClassName = "VodkaD3D12DemoClass";
    if (!RegisterClassA(&wc)) {
        die("RegisterClassA failed", HRESULT_FROM_WIN32(GetLastError()));
    }

    HWND hwnd = CreateWindowExA(
        WS_EX_TOPMOST,
        wc.lpszClassName,
        "VODKA D3D12 Demo",
        WS_POPUP | WS_VISIBLE,
        40, 40, (int)width, (int)height,
        NULL, NULL, hinst, NULL
    );
    if (!hwnd) {
        die("CreateWindowExA failed", HRESULT_FROM_WIN32(GetLastError()));
    }
    ShowWindow(hwnd, SW_SHOW);
    UpdateWindow(hwnd);

    IDXGIFactory4 *factory = NULL;
    HRESULT hr = CreateDXGIFactory1(&IID_IDXGIFactory4, (void **)&factory);
    if (FAILED(hr)) die("CreateDXGIFactory1 failed", hr);

    IDXGIAdapter1 *adapter = NULL;
    hr = IDXGIFactory4_EnumAdapters1(factory, 0, &adapter);
    if (FAILED(hr)) die("EnumAdapters1(0) failed", hr);

    DXGI_ADAPTER_DESC1 desc;
    memset(&desc, 0, sizeof(desc));
    if (SUCCEEDED(IDXGIAdapter1_GetDesc1(adapter, &desc))) {
        printf("D3D12_DEMO_ADAPTER: %ls (vendor=0x%04x device=0x%04x vram=%lluMB)\n",
               desc.Description, desc.VendorId, desc.DeviceId,
               (unsigned long long)(desc.DedicatedVideoMemory / (1024ULL * 1024ULL)));
        fflush(stdout);
    }

    ID3D12Device *device = NULL;
    hr = D3D12CreateDevice((IUnknown *)adapter, D3D_FEATURE_LEVEL_11_0,
                           &IID_ID3D12Device, (void **)&device);
    if (FAILED(hr)) die("D3D12CreateDevice failed", hr);

    ID3D12RootSignature *root_sig = NULL;
    ID3D12PipelineState *pso = NULL;
    if (use_xbox_shaders) {
        /*
         * Matches crates/larp-shader/src/emit/host.rs::root_signature_for:
         *   param 0 (VS): 32-bit constants b0, space0 (1 dword)
         *   param 1 (PS): 32-bit constants b0, space0 (4 dwords = RGBA color)
         */
        D3D12_ROOT_PARAMETER rparams[2];
        memset(rparams, 0, sizeof(rparams));
        rparams[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        rparams[0].Constants.ShaderRegister = 0;
        rparams[0].Constants.RegisterSpace = 0;
        rparams[0].Constants.Num32BitValues = 1;
        rparams[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_VERTEX;

        rparams[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
        rparams[1].Constants.ShaderRegister = 0;
        rparams[1].Constants.RegisterSpace = 0;
        rparams[1].Constants.Num32BitValues = 4;
        rparams[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

        D3D12_ROOT_SIGNATURE_DESC rsdesc;
        memset(&rsdesc, 0, sizeof(rsdesc));
        rsdesc.NumParameters = 2;
        rsdesc.pParameters = rparams;
        rsdesc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;

        ID3DBlob *rs_blob = NULL;
        ID3DBlob *rs_err = NULL;
        hr = D3D12SerializeRootSignature(&rsdesc, D3D_ROOT_SIGNATURE_VERSION_1, &rs_blob, &rs_err);
        if (FAILED(hr)) die("D3D12SerializeRootSignature failed", hr);

        hr = ID3D12Device_CreateRootSignature(
            device, 0,
            ID3D10Blob_GetBufferPointer(rs_blob),
            ID3D10Blob_GetBufferSize(rs_blob),
            &IID_ID3D12RootSignature,
            (void **)&root_sig);
        ID3D10Blob_Release(rs_blob);
        if (rs_err) ID3D10Blob_Release(rs_err);
        if (FAILED(hr)) die("CreateRootSignature failed", hr);

        D3D12_GRAPHICS_PIPELINE_STATE_DESC pso_desc;
        memset(&pso_desc, 0, sizeof(pso_desc));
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

        hr = ID3D12Device_CreateGraphicsPipelineState(
            device, &pso_desc, &IID_ID3D12PipelineState, (void **)&pso);
        if (FAILED(hr)) die("CreateGraphicsPipelineState(VODKA Xbox DXIL) failed", hr);
        printf("D3D12_DEMO_XBOX_PSO_OK vs=%zu ps=%zu\n", vs_len, ps_len);
        fflush(stdout);
    }

    D3D12_COMMAND_QUEUE_DESC qdesc;
    memset(&qdesc, 0, sizeof(qdesc));
    qdesc.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    qdesc.Flags = D3D12_COMMAND_QUEUE_FLAG_NONE;

    ID3D12CommandQueue *queue = NULL;
    hr = ID3D12Device_CreateCommandQueue(device, &qdesc, &IID_ID3D12CommandQueue, (void **)&queue);
    if (FAILED(hr)) die("CreateCommandQueue failed", hr);

    DXGI_SWAP_CHAIN_DESC1 scdesc;
    memset(&scdesc, 0, sizeof(scdesc));
    scdesc.Width = width;
    scdesc.Height = height;
    scdesc.Format = DXGI_FORMAT_R8G8B8A8_UNORM;
    scdesc.SampleDesc.Count = 1;
    scdesc.BufferUsage = DXGI_USAGE_RENDER_TARGET_OUTPUT;
    scdesc.BufferCount = 2;
    scdesc.SwapEffect = DXGI_SWAP_EFFECT_FLIP_DISCARD;

    IDXGISwapChain1 *sc1 = NULL;
    hr = IDXGIFactory4_CreateSwapChainForHwnd(
        factory, (IUnknown *)queue, hwnd, &scdesc, NULL, NULL, &sc1);
    if (FAILED(hr)) die("CreateSwapChainForHwnd failed", hr);

    IDXGISwapChain3 *swapchain = NULL;
    hr = IDXGISwapChain1_QueryInterface(sc1, &IID_IDXGISwapChain3, (void **)&swapchain);
    if (FAILED(hr)) die("QueryInterface IDXGISwapChain3 failed", hr);
    IDXGISwapChain1_Release(sc1);

    D3D12_DESCRIPTOR_HEAP_DESC heap_desc;
    memset(&heap_desc, 0, sizeof(heap_desc));
    heap_desc.NumDescriptors = 2;
    heap_desc.Type = D3D12_DESCRIPTOR_HEAP_TYPE_RTV;
    heap_desc.Flags = D3D12_DESCRIPTOR_HEAP_FLAG_NONE;

    ID3D12DescriptorHeap *rtv_heap = NULL;
    hr = ID3D12Device_CreateDescriptorHeap(device, &heap_desc, &IID_ID3D12DescriptorHeap, (void **)&rtv_heap);
    if (FAILED(hr)) die("CreateDescriptorHeap failed", hr);

    UINT rtv_stride = ID3D12Device_GetDescriptorHandleIncrementSize(device, D3D12_DESCRIPTOR_HEAP_TYPE_RTV);
    D3D12_CPU_DESCRIPTOR_HANDLE rtv_start =
        ID3D12DescriptorHeap_GetCPUDescriptorHandleForHeapStart(rtv_heap);

    ID3D12Resource *targets[2] = { NULL, NULL };
    for (UINT i = 0; i < 2; i++) {
        hr = IDXGISwapChain3_GetBuffer(swapchain, i, &IID_ID3D12Resource, (void **)&targets[i]);
        if (FAILED(hr)) die("SwapChain GetBuffer failed", hr);
        D3D12_CPU_DESCRIPTOR_HANDLE h = rtv_start;
        h.ptr += (SIZE_T)i * rtv_stride;
        ID3D12Device_CreateRenderTargetView(device, targets[i], NULL, h);
    }

    ID3D12CommandAllocator *alloc = NULL;
    hr = ID3D12Device_CreateCommandAllocator(device, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                             &IID_ID3D12CommandAllocator, (void **)&alloc);
    if (FAILED(hr)) die("CreateCommandAllocator failed", hr);

    ID3D12GraphicsCommandList *cmdlist = NULL;
    hr = ID3D12Device_CreateCommandList(device, 0, D3D12_COMMAND_LIST_TYPE_DIRECT,
                                        alloc, pso, &IID_ID3D12GraphicsCommandList, (void **)&cmdlist);
    if (FAILED(hr)) die("CreateCommandList failed", hr);
    ID3D12GraphicsCommandList_Close(cmdlist);

    ID3D12Fence *fence = NULL;
    hr = ID3D12Device_CreateFence(device, 0, D3D12_FENCE_FLAG_NONE, &IID_ID3D12Fence, (void **)&fence);
    if (FAILED(hr)) die("CreateFence failed", hr);

    HANDLE fence_event = CreateEventA(NULL, FALSE, FALSE, NULL);
    if (!fence_event) die("CreateEventA failed", HRESULT_FROM_WIN32(GetLastError()));

    UINT64 fence_val = 0;
    const float black[4]   = { 0.0f, 0.0f, 0.0f, 1.0f };
    const float magenta[4] = { 1.0f, 0.0f, 1.0f, 1.0f };
    const float cyan[4]    = { 0.0f, 1.0f, 1.0f, 1.0f };
    D3D12_VIEWPORT vp = { 0.0f, 0.0f, (float)width, (float)height, 0.0f, 1.0f };
    D3D12_RECT scissor = { 0, 0, (LONG)width, (LONG)height };

    for (int frame = 0; frame < 20; frame++) {
        MSG msg;
        while (PeekMessageA(&msg, NULL, 0, 0, PM_REMOVE)) {
            TranslateMessage(&msg);
            DispatchMessageA(&msg);
        }

        UINT back = IDXGISwapChain3_GetCurrentBackBufferIndex(swapchain);
        hr = ID3D12CommandAllocator_Reset(alloc);
        if (FAILED(hr)) die("CommandAllocator Reset failed", hr);
        hr = ID3D12GraphicsCommandList_Reset(cmdlist, alloc, pso);
        if (FAILED(hr)) die("CommandList Reset failed", hr);

        D3D12_RESOURCE_BARRIER barrier;
        memset(&barrier, 0, sizeof(barrier));
        barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_TRANSITION;
        barrier.Transition.pResource = targets[back];
        barrier.Transition.Subresource = D3D12_RESOURCE_BARRIER_ALL_SUBRESOURCES;
        barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_PRESENT;
        barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_RENDER_TARGET;
        ID3D12GraphicsCommandList_ResourceBarrier(cmdlist, 1, &barrier);

        D3D12_CPU_DESCRIPTOR_HANDLE rtv = rtv_start;
        rtv.ptr += (SIZE_T)back * rtv_stride;
        const float *color = (frame < 10) ? magenta : cyan;

        if (use_xbox_shaders) {
            /* Clear to BLACK first so ONLY VODKA's translated Xbox RDNA2 VS+PS write magenta/cyan! */
            ID3D12GraphicsCommandList_ClearRenderTargetView(cmdlist, rtv, black, 0, NULL);
            ID3D12GraphicsCommandList_OMSetRenderTargets(cmdlist, 1, &rtv, FALSE, NULL);
            ID3D12GraphicsCommandList_RSSetViewports(cmdlist, 1, &vp);
            ID3D12GraphicsCommandList_RSSetScissorRects(cmdlist, 1, &scissor);
            ID3D12GraphicsCommandList_SetGraphicsRootSignature(cmdlist, root_sig);
            ID3D12GraphicsCommandList_SetPipelineState(cmdlist, pso);
            ID3D12GraphicsCommandList_IASetPrimitiveTopology(cmdlist, D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
            UINT zero = 0;
            ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cmdlist, 0, 1, &zero, 0);
            ID3D12GraphicsCommandList_SetGraphicsRoot32BitConstants(cmdlist, 1, 4, color, 0);
            ID3D12GraphicsCommandList_DrawInstanced(cmdlist, 3, 1, 0, 0);
        } else {
            ID3D12GraphicsCommandList_ClearRenderTargetView(cmdlist, rtv, color, 0, NULL);
        }

        barrier.Transition.StateBefore = D3D12_RESOURCE_STATE_RENDER_TARGET;
        barrier.Transition.StateAfter = D3D12_RESOURCE_STATE_PRESENT;
        ID3D12GraphicsCommandList_ResourceBarrier(cmdlist, 1, &barrier);

        hr = ID3D12GraphicsCommandList_Close(cmdlist);
        if (FAILED(hr)) die("CommandList Close failed", hr);

        ID3D12CommandList *lists[1] = { (ID3D12CommandList *)cmdlist };
        ID3D12CommandQueue_ExecuteCommandLists(queue, 1, lists);

        hr = IDXGISwapChain3_Present(swapchain, 1, 0);
        if (FAILED(hr)) die("SwapChain Present failed", hr);

        fence_val++;
        hr = ID3D12CommandQueue_Signal(queue, fence, fence_val);
        if (FAILED(hr)) die("CommandQueue Signal failed", hr);
        if (ID3D12Fence_GetCompletedValue(fence) < fence_val) {
            hr = ID3D12Fence_SetEventOnCompletion(fence, fence_val, fence_event);
            if (FAILED(hr)) die("Fence SetEventOnCompletion failed", hr);
            WaitForSingleObject(fence_event, 15000);
        }

        printf("D3D12_DEMO_FRAME %d color=%s xbox_shaders=%d\n",
               frame, (frame < 10) ? "magenta" : "cyan", use_xbox_shaders);
        fflush(stdout);

        if (frame == 5) {
            write_file_str(ready1, "magenta\n");
            wait_for_file_or_ms(ack1, 90000);
        } else if (frame == 15) {
            write_file_str(ready2, "cyan\n");
            wait_for_file_or_ms(ack2, 90000);
        } else {
            Sleep(25);
        }
    }

    CloseHandle(fence_event);
    ID3D12Fence_Release(fence);
    ID3D12GraphicsCommandList_Release(cmdlist);
    ID3D12CommandAllocator_Release(alloc);
    for (UINT i = 0; i < 2; i++) ID3D12Resource_Release(targets[i]);
    ID3D12DescriptorHeap_Release(rtv_heap);
    IDXGISwapChain3_Release(swapchain);
    ID3D12CommandQueue_Release(queue);
    if (pso) ID3D12PipelineState_Release(pso);
    if (root_sig) ID3D12RootSignature_Release(root_sig);
    ID3D12Device_Release(device);
    IDXGIAdapter1_Release(adapter);
    IDXGIFactory4_Release(factory);
    DestroyWindow(hwnd);
    free(vs_bytes);
    free(ps_bytes);

    char summary[128];
    snprintf(summary, sizeof(summary), "D3D12_DEMO_OK frames=20 xbox_shaders=%d\n", use_xbox_shaders);
    write_file_str(done_path, summary);
    fputs(summary, stdout);
    fflush(stdout);
    return 0;
}
