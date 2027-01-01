#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <d3d11_4.h>
#include <d3d12.h>
#include <dxgi1_2.h>
#include <wrl/client.h>

#include <iostream>
#include <memory>
#include <stdexcept>
#include <string>

namespace {
using Microsoft::WRL::ComPtr;
using Handle = std::unique_ptr<void, decltype(&CloseHandle)>;

void check(HRESULT result, const char *operation) {
    if (FAILED(result)) {
        std::cerr << operation << " failed (HRESULT 0x" << std::hex << static_cast<unsigned long>(result) << ")\n";
        throw std::runtime_error(operation);
    }
}

struct DesktopFrame {
    IDXGIOutputDuplication *stream;
    ~DesktopFrame() { stream->ReleaseFrame(); }
};

int probe(IDXGIAdapter1 *adapter, IDXGIOutput *output) {
    DXGI_ADAPTER_DESC1 adapterInfo{};
    check(adapter->GetDesc1(&adapterInfo), "GetDesc1");
    DXGI_OUTPUT_DESC outputInfo{};
    check(output->GetDesc(&outputInfo), "GetDesc");
    std::wcout << outputInfo.DeviceName << L" on " << adapterInfo.Description
               << ((adapterInfo.Flags & DXGI_ADAPTER_FLAG_SOFTWARE) ? L" (software)" : L"") << std::endl;

    ComPtr<ID3D12Device> renderer;
    check(D3D12CreateDevice(adapter, D3D_FEATURE_LEVEL_11_0, IID_PPV_ARGS(&renderer)), "D3D12CreateDevice");
    ComPtr<ID3D11Device> capture;
    ComPtr<ID3D11DeviceContext> context;
    check(D3D11CreateDevice(adapter, D3D_DRIVER_TYPE_UNKNOWN, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT,
                            nullptr, 0, D3D11_SDK_VERSION, &capture, nullptr, &context), "D3D11CreateDevice");
    ComPtr<IDXGIOutput1> desktop;
    check(output->QueryInterface(IID_PPV_ARGS(&desktop)), "Query IDXGIOutput1");
    ComPtr<IDXGIOutputDuplication> stream;
    check(desktop->DuplicateOutput(capture.Get(), &stream), "DuplicateOutput");
    DXGI_OUTDUPL_FRAME_INFO frameInfo{};
    ComPtr<IDXGIResource> frame;
    check(stream->AcquireNextFrame(3000, &frameInfo, &frame), "AcquireNextFrame");
    DesktopFrame acquired{stream.Get()};
    ComPtr<ID3D11Texture2D> input;
    check(frame.As(&input), "Query captured texture");
    D3D11_TEXTURE2D_DESC source{};
    input->GetDesc(&source);

    D3D12_HEAP_PROPERTIES gpuHeap{};
    gpuHeap.Type = D3D12_HEAP_TYPE_DEFAULT;
    gpuHeap.CreationNodeMask = gpuHeap.VisibleNodeMask = 1;
    D3D12_RESOURCE_DESC description{};
    description.Dimension = D3D12_RESOURCE_DIMENSION_TEXTURE2D;
    description.Width = source.Width;
    description.Height = source.Height;
    description.DepthOrArraySize = description.MipLevels = 1;
    description.Format = source.Format;
    description.SampleDesc.Count = 1;
    description.Flags = D3D12_RESOURCE_FLAG_ALLOW_SIMULTANEOUS_ACCESS | D3D12_RESOURCE_FLAG_ALLOW_RENDER_TARGET;
    ComPtr<ID3D12Resource> sharedTexture;
    check(renderer->CreateCommittedResource(&gpuHeap, D3D12_HEAP_FLAG_SHARED, &description,
          D3D12_RESOURCE_STATE_COMMON, nullptr, IID_PPV_ARGS(&sharedTexture)), "Create shared GPU texture");
    HANDLE rawTexture = nullptr;
    check(renderer->CreateSharedHandle(sharedTexture.Get(), nullptr, GENERIC_ALL, nullptr, &rawTexture),
          "Share GPU texture");
    Handle textureHandle(rawTexture, CloseHandle);
    ComPtr<ID3D11Device1> capture11;
    check(capture.As(&capture11), "Query ID3D11Device1");
    ComPtr<ID3D11Texture2D> target;
    check(capture11->OpenSharedResource1(textureHandle.get(), IID_PPV_ARGS(&target)), "Import texture on D3D11");

    ComPtr<ID3D12Fence> fence;
    check(renderer->CreateFence(0, D3D12_FENCE_FLAG_SHARED, IID_PPV_ARGS(&fence)), "Create shared fence");
    HANDLE rawFence = nullptr;
    check(renderer->CreateSharedHandle(fence.Get(), nullptr, GENERIC_ALL, nullptr, &rawFence), "Share fence");
    Handle fenceHandle(rawFence, CloseHandle);
    ComPtr<ID3D11Device5> fenceDevice;
    check(capture.As(&fenceDevice), "Query ID3D11Device5");
    ComPtr<ID3D11Fence> captureFence;
    check(fenceDevice->OpenSharedFence(fenceHandle.get(), IID_PPV_ARGS(&captureFence)), "Import fence on D3D11");
    ComPtr<ID3D11DeviceContext4> fenceContext;
    check(context.As(&fenceContext), "Query ID3D11DeviceContext4");
    fenceContext->CopyResource(target.Get(), input.Get());
    check(fenceContext->Signal(captureFence.Get(), 1), "Signal GPU capture completion");
    fenceContext->Flush();

    D3D12_COMMAND_QUEUE_DESC queueDescription{};
    queueDescription.Type = D3D12_COMMAND_LIST_TYPE_DIRECT;
    ComPtr<ID3D12CommandQueue> queue;
    check(renderer->CreateCommandQueue(&queueDescription, IID_PPV_ARGS(&queue)), "Create D3D12 queue");
    ComPtr<ID3D12Resource> destination;
    check(renderer->CreateCommittedResource(&gpuHeap, D3D12_HEAP_FLAG_NONE, &description,
          D3D12_RESOURCE_STATE_COPY_DEST, nullptr, IID_PPV_ARGS(&destination)), "Create destination GPU texture");
    ComPtr<ID3D12CommandAllocator> allocator;
    check(renderer->CreateCommandAllocator(D3D12_COMMAND_LIST_TYPE_DIRECT, IID_PPV_ARGS(&allocator)), "Create allocator");
    ComPtr<ID3D12GraphicsCommandList> commands;
    check(renderer->CreateCommandList(0, D3D12_COMMAND_LIST_TYPE_DIRECT, allocator.Get(), nullptr,
          IID_PPV_ARGS(&commands)), "Create command list");
    commands->CopyResource(destination.Get(), sharedTexture.Get());
    check(commands->Close(), "Close command list");

    check(queue->Wait(fence.Get(), 1), "Wait for D3D11 texture on the D3D12 queue");
    ID3D12CommandList *pending[] = {commands.Get()};
    queue->ExecuteCommandLists(1, pending);
    check(queue->Signal(fence.Get(), 2), "Signal D3D12 copy completion");
    Handle completion(CreateEventW(nullptr, FALSE, FALSE, nullptr), CloseHandle);
    if (!completion) throw std::runtime_error("CreateEvent");
    check(fence->SetEventOnCompletion(2, completion.get()), "Wait for completed GPU copy");
    if (WaitForSingleObject(completion.get(), 5000) != WAIT_OBJECT_0)
        throw std::runtime_error("GPU copy timed out");
    check(renderer->GetDeviceRemovedReason(), "Check D3D12 device health");
    std::cout << "Completed " << source.Width << "x" << source.Height
              << " capture and D3D12 GPU copy without mapping pixels to the CPU.\n";
    return 0;
}
} // namespace

int wmain(int argc, wchar_t **argv) {
    if (argc != 2 || std::wstring(argv[1]) == L"--help") {
        std::wcout << L"Usage: RayLiminal-gpu-probe.exe DISPLAY2\n"
                      L"Tests one desktop frame selected by Windows display number. No image is saved.\n";
        return argc == 2 ? 0 : 2;
    }
    try {
        const std::wstring wanted = L"\\\\.\\" + std::wstring(argv[1]);
        ComPtr<IDXGIFactory1> factory;
        check(CreateDXGIFactory1(IID_PPV_ARGS(&factory)), "Create DXGI factory");
        for (UINT i = 0; ; ++i) {
            ComPtr<IDXGIAdapter1> adapter;
            const auto status = factory->EnumAdapters1(i, &adapter);
            if (status == DXGI_ERROR_NOT_FOUND) break;
            check(status, "Enumerate adapter");
            for (UINT j = 0; ; ++j) {
                ComPtr<IDXGIOutput> output;
                const auto found = adapter->EnumOutputs(j, &output);
                if (found == DXGI_ERROR_NOT_FOUND) break;
                check(found, "Enumerate display");
                DXGI_OUTPUT_DESC info{};
                check(output->GetDesc(&info), "Describe display");
                if (info.AttachedToDesktop && wanted == info.DeviceName) return probe(adapter.Get(), output.Get());
            }
        }
        std::wcerr << L"Active display not found: " << wanted << L'\n';
        return 2;
    } catch (const std::exception &error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
