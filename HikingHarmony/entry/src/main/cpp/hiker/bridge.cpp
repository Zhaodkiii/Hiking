#include "renderer.h"
#include "napi/native_api.h"
#include <memory>
#include <cstring>
#include <mutex>
#include <unordered_set>

namespace {
using Model = std::shared_ptr<const hiker::Bytes>;
// Keep an opaque external handle rather than mixing napi_wrap and native
// object tags. Reject unknown handles before touching their storage.
std::mutex handlesMutex;
std::unordered_set<void*> handles;
napi_value invalid(napi_env env, const char *reason) {
    napi_throw_error(env, nullptr, reason);
    return nullptr;
}

napi_value loadMesh(napi_env env, napi_callback_info info) {
    napi_value bytes, obj, backing;
    size_t argc=1, length=0, offset=0;
    void *data=nullptr;
    napi_typedarray_type type;
    if (napi_get_cb_info(env,info,&argc,&bytes,nullptr,nullptr)!=napi_ok || argc!=1 ||
        napi_get_typedarray_info(env,bytes,&type,&length,&data,&backing,&offset)!=napi_ok ||
        type!=napi_uint8_array || !data || length<28 || length>16777216 ||
        std::memcmp(data,"glTF",4)!=0) return invalid(env,"GLB bytes");
    const auto start = static_cast<uint8_t*>(data);
    auto mesh = std::make_unique<Model>(std::make_shared<hiker::Bytes>(start,start+length));
    auto drop = [](napi_env, void *value, void*) {
        std::lock_guard<std::mutex> lock(handlesMutex);
        handles.erase(value);
        delete static_cast<Model*>(value);
    };
    if (napi_create_external(env,mesh.get(),drop,nullptr,&obj)!=napi_ok)
        return invalid(env,"create model handle");
    std::lock_guard<std::mutex> lock(handlesMutex);
    handles.insert(mesh.get());
    mesh.release();
    return obj;
}

// Free mesh data when the last viewer closes, without waiting for ArkTS GC.
// Any queued frame has retained an independent shared_ptr in Work.
napi_value releaseMesh(napi_env env, napi_callback_info info) {
    napi_value value;
    size_t count=1;
    void *model=nullptr;
    if (napi_get_cb_info(env,info,&count,&value,nullptr,nullptr)!=napi_ok || count!=1 ||
        napi_get_value_external(env,value,&model)!=napi_ok || !model)
        return invalid(env,"release handle");
    {
        std::lock_guard<std::mutex> lock(handlesMutex);
        if (handles.count(model)) static_cast<Model*>(model)->reset();
    }
    napi_get_undefined(env,&value);
    return value;
}

struct Work {
    Model mesh;
    std::vector<float> pose;
    int32_t w=0, h=0;
    hiker::Bytes rgba;
    napi_async_work task=nullptr;
    napi_deferred deferred=nullptr;
    bool ok=false;
};

void execute(napi_env, void *data) {
    auto &work=*static_cast<Work*>(data);
    work.ok=hiker::render(*work.mesh,work.pose,work.w,work.h,work.rgba);
}

void finish(napi_env env, napi_status status, void *data) {
    std::unique_ptr<Work> work(static_cast<Work*>(data));
    napi_value result=nullptr;
    void *pixels=nullptr;
    if (status==napi_ok && work->ok &&
        napi_create_arraybuffer(env,work->rgba.size(),&pixels,&result)==napi_ok && pixels) {
        std::memcpy(pixels,work->rgba.data(),work->rgba.size());
        napi_resolve_deferred(env,work->deferred,result);
    } else {
        napi_create_string_utf8(env,"Unable to draw trail model",NAPI_AUTO_LENGTH,&result);
        napi_reject_deferred(env,work->deferred,result);
    }
    napi_delete_async_work(env,work->task);
}

napi_value renderFrame(napi_env env, napi_callback_info info) {
    napi_value args[4], label, promise;
    size_t argc=4, length=0;
    void *model=nullptr, *data=nullptr;
    auto work=std::make_unique<Work>();
    if (napi_get_cb_info(env,info,&argc,args,nullptr,nullptr)!=napi_ok || argc!=4)
        return invalid(env,"frame arguments");
    if (napi_get_value_external(env,args[0],&model)!=napi_ok || !model)
        return invalid(env,"frame handle");
    {
        std::lock_guard<std::mutex> lock(handlesMutex);
        if (handles.count(model)) work->mesh=*static_cast<Model*>(model);
    }
    if (!work->mesh) return invalid(env,"unknown frame handle");
    if (napi_get_arraybuffer_info(env,args[1],&data,&length)!=napi_ok || !data)
        return invalid(env,"frame buffer");
    if (length<2*hiker::STRIDE*sizeof(float) || length>32*hiker::STRIDE*sizeof(float) ||
        length%(hiker::STRIDE*sizeof(float))) return invalid(env,"frame stride");
    if (napi_get_value_int32(env,args[2],&work->w)!=napi_ok ||
        napi_get_value_int32(env,args[3],&work->h)!=napi_ok) return invalid(env,"frame size");
    work->pose.resize(length/sizeof(float));
    std::memcpy(work->pose.data(),data,length);
    if (napi_create_string_utf8(env,"HikerFrame",NAPI_AUTO_LENGTH,&label)!=napi_ok ||
        napi_create_promise(env,&work->deferred,&promise)!=napi_ok ||
        napi_create_async_work(env,nullptr,label,execute,finish,work.get(),&work->task)!=napi_ok)
        return invalid(env,"create frame task");
    if (napi_queue_async_work(env,work->task)!=napi_ok) {
        napi_delete_async_work(env,work->task);
        return invalid(env,"queue frame task");
    }
    work.release();
    return promise;
}

napi_value init(napi_env env, napi_value exports) {
    napi_property_descriptor props[] = {
        {"loadMesh",nullptr,loadMesh,nullptr,nullptr,nullptr,napi_default,nullptr},
        {"releaseMesh",nullptr,releaseMesh,nullptr,nullptr,nullptr,napi_default,nullptr},
        {"renderFrame",nullptr,renderFrame,nullptr,nullptr,nullptr,napi_default,nullptr}
    };
    napi_define_properties(env,exports,3,props);
    return exports;
}
napi_module module = {1,0,nullptr,init,"hiker",nullptr,{0}};
}

extern "C" __attribute__((constructor)) void RegisterHikerModule() {
    napi_module_register(&module);
}
