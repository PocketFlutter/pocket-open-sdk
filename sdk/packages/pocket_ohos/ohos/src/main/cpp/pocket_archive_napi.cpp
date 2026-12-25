#include <napi/native_api.h>

#include <algorithm>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <exception>
#include <mutex>
#include <new>
#include <string>
#include <vector>

#include "pocket_archive_native.h"

namespace {

constexpr size_t kMaxArgumentBytes = 1u << 20;
constexpr size_t kNativeErrorBufferSize = 512;
constexpr double kMaxSafeDoubleInteger = 9007199254740991.0;

std::mutex g_extractMutex;

void SecureClear(std::string *value) {
  if (value == nullptr || value->empty()) return;
  volatile char *bytes = value->data();
  for (size_t i = 0; i < value->size(); ++i) {
    bytes[i] = 0;
  }
  value->clear();
}

bool IsRootPath(const std::string &path) {
  if (path.empty()) return true;
  for (char ch : path) {
    if (ch != '/') return false;
  }
  return true;
}

bool ReadUtf8String(napi_env env, napi_value value, bool allowNullOrEmpty,
                    std::string *output, bool *hasNonEmptyValue) {
  output->clear();
  *hasNonEmptyValue = false;
  napi_valuetype valueType = napi_undefined;
  if (napi_typeof(env, value, &valueType) != napi_ok) {
    return false;
  }
  if (valueType == napi_null || valueType == napi_undefined) {
    return allowNullOrEmpty;
  }
  if (valueType != napi_string) {
    return false;
  }

  size_t byteLength = 0;
  if (napi_get_value_string_utf8(env, value, nullptr, 0, &byteLength) != napi_ok) {
    return false;
  }
  if (byteLength == 0) {
    return allowNullOrEmpty;
  }
  if (byteLength > kMaxArgumentBytes) {
    return false;
  }

  std::vector<char> buffer(byteLength + 1, '\0');
  size_t copied = 0;
  if (napi_get_value_string_utf8(env, value, buffer.data(), buffer.size(),
                                 &copied) != napi_ok ||
      copied != byteLength) {
    std::fill(buffer.begin(), buffer.end(), '\0');
    return false;
  }
  for (size_t i = 0; i < copied; ++i) {
    if (buffer[i] == '\0') {
      std::fill(buffer.begin(), buffer.end(), '\0');
      return false;
    }
  }
  output->assign(buffer.data(), copied);
  std::fill(buffer.begin(), buffer.end(), '\0');
  *hasNonEmptyValue = true;
  return true;
}

bool ReadPositiveQuota(napi_env env, napi_value value, uint64_t *output) {
  *output = 0;
  napi_valuetype valueType = napi_undefined;
  if (napi_typeof(env, value, &valueType) != napi_ok) {
    return false;
  }
  if (valueType == napi_bigint) {
    int64_t signedQuota = 0;
    bool lossless = false;
    if (napi_get_value_bigint_int64(env, value, &signedQuota, &lossless) !=
            napi_ok ||
        !lossless || signedQuota <= 0) {
      return false;
    }
    *output = static_cast<uint64_t>(signedQuota);
    return true;
  }
  if (valueType == napi_number) {
    double rawNumber = 0.0;
    if (napi_get_value_double(env, value, &rawNumber) != napi_ok ||
        !std::isfinite(rawNumber) || rawNumber < 1.0 ||
        rawNumber > kMaxSafeDoubleInteger ||
        std::floor(rawNumber) != rawNumber) {
      return false;
    }
    *output = static_cast<uint64_t>(rawNumber);
    return true;
  }
  return false;
}

napi_value CreateOutcomeObject(napi_env env, int32_t status,
                               const char *message) {
  napi_value obj = nullptr;
  napi_create_object(env, &obj);
  napi_value statusVal = nullptr;
  napi_create_int32(env, status, &statusVal);
  napi_value msgVal = nullptr;
  napi_create_string_utf8(env, message == nullptr ? "" : message,
                          NAPI_AUTO_LENGTH, &msgVal);
  if (obj != nullptr && statusVal != nullptr && msgVal != nullptr) {
    napi_set_named_property(env, obj, "status", statusVal);
    napi_set_named_property(env, obj, "message", msgVal);
  }
  return obj;
}

struct ExtractWorkContext {
  napi_async_work work = nullptr;
  napi_deferred deferred = nullptr;
  std::string archivePath;
  std::string destinationPath;
  std::string password;
  bool hasPassword = false;
  uint64_t maxOutputBytes = 0;
  int32_t status = 1;
  std::string errorMessage;

  ~ExtractWorkContext() {
    SecureClear(&password);
    SecureClear(&archivePath);
    SecureClear(&destinationPath);
  }
};

void ExecuteExtractWork(napi_env /*env*/, void *data) {
  auto *ctx = static_cast<ExtractWorkContext *>(data);
  if (ctx == nullptr) return;

  try {
    std::lock_guard<std::mutex> lock(g_extractMutex);
    std::vector<char> nativeError(kNativeErrorBufferSize, '\0');
    const char *passwordPtr = ctx->hasPassword ? ctx->password.c_str() : nullptr;
    ctx->status = pocket_archive_extract(
        ctx->archivePath.c_str(), ctx->destinationPath.c_str(), passwordPtr,
        ctx->maxOutputBytes, nativeError.data(), nativeError.size());
    if (ctx->status != 0) {
      ctx->errorMessage =
          nativeError.front() == '\0' ? "native-error" : nativeError.data();
    }
    std::fill(nativeError.begin(), nativeError.end(), '\0');
  } catch (const std::bad_alloc &) {
    ctx->status = 8;
    ctx->errorMessage = "out-of-memory";
  } catch (const std::exception &) {
    ctx->status = 9;
    ctx->errorMessage = "native-exception";
  } catch (...) {
    ctx->status = 9;
    ctx->errorMessage = "native-exception";
  }
  SecureClear(&ctx->password);
}

void CompleteExtractWork(napi_env env, napi_status workStatus, void *data) {
  auto *ctx = static_cast<ExtractWorkContext *>(data);
  if (ctx == nullptr) return;

  if (workStatus == napi_cancelled) {
    ctx->status = 10;
    ctx->errorMessage = "cancelled";
  } else if (workStatus != napi_ok && ctx->status == 0) {
    ctx->status = 9;
    ctx->errorMessage = "async-work-failed";
  }

  napi_value outcome = CreateOutcomeObject(
      env, ctx->status, ctx->status == 0 ? "" : ctx->errorMessage.c_str());
  if (outcome != nullptr) {
    napi_resolve_deferred(env, ctx->deferred, outcome);
  } else {
    napi_value undefinedVal = nullptr;
    napi_get_undefined(env, &undefinedVal);
    napi_reject_deferred(env, ctx->deferred, undefinedVal);
  }

  if (ctx->work != nullptr) {
    napi_delete_async_work(env, ctx->work);
    ctx->work = nullptr;
  }
  delete ctx;
}

napi_value ExtractAsync(napi_env env, napi_callback_info info) {
  napi_deferred deferred = nullptr;
  napi_value promise = nullptr;
  if (napi_create_promise(env, &deferred, &promise) != napi_ok) {
    return nullptr;
  }

  size_t argc = 4;
  napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
  if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok ||
      argc < 3) {
    napi_resolve_deferred(
        env, deferred, CreateOutcomeObject(env, 1, "invalid-arguments"));
    return promise;
  }

  ExtractWorkContext *ctx = nullptr;
  try {
    ctx = new ExtractWorkContext();
  } catch (const std::bad_alloc &) {
    napi_resolve_deferred(
        env, deferred, CreateOutcomeObject(env, 8, "out-of-memory"));
    return promise;
  }
  ctx->deferred = deferred;

  bool hasArchive = false;
  bool hasDestination = false;
  const napi_value passwordArg = argc >= 4 ? args[3] : nullptr;
  bool validPassword = true;
  if (passwordArg != nullptr) {
    validPassword = ReadUtf8String(env, passwordArg, true, &ctx->password,
                                   &ctx->hasPassword);
  }

  const bool validArgs =
      validPassword &&
      ReadUtf8String(env, args[0], false, &ctx->archivePath, &hasArchive) &&
      ReadUtf8String(env, args[1], false, &ctx->destinationPath,
                     &hasDestination) &&
      ReadPositiveQuota(env, args[2], &ctx->maxOutputBytes) && hasArchive &&
      hasDestination && ctx->archivePath.front() == '/' &&
      ctx->destinationPath.front() == '/' &&
      !IsRootPath(ctx->destinationPath);

  if (!validArgs) {
    delete ctx;
    napi_resolve_deferred(
        env, deferred, CreateOutcomeObject(env, 1, "invalid-arguments"));
    return promise;
  }

  napi_value workName = nullptr;
  if (napi_create_string_utf8(env, "pocket_archive_extract", NAPI_AUTO_LENGTH,
                              &workName) != napi_ok ||
      napi_create_async_work(env, nullptr, workName, ExecuteExtractWork,
                             CompleteExtractWork, ctx, &ctx->work) != napi_ok ||
      napi_queue_async_work(env, ctx->work) != napi_ok) {
    if (ctx->work != nullptr) {
      napi_delete_async_work(env, ctx->work);
      ctx->work = nullptr;
    }
    delete ctx;
    napi_resolve_deferred(
        env, deferred,
        CreateOutcomeObject(env, 9, "archive-worker-unavailable"));
    return promise;
  }

  return promise;
}

napi_value InitModule(napi_env env, napi_value exports) {
  napi_property_descriptor descriptors[] = {
      {"extractAsync", nullptr, ExtractAsync, nullptr, nullptr, nullptr,
       napi_default, nullptr},
  };
  napi_define_properties(
      env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
  return exports;
}

napi_module g_pocketArchiveModule = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = InitModule,
    .nm_modname = "pocket_archive_napi",
    .nm_priv = nullptr,
    .reserved = {0},
};

}  // namespace

extern "C" __attribute__((constructor)) void RegisterPocketArchiveModule() {
  napi_module_register(&g_pocketArchiveModule);
}
