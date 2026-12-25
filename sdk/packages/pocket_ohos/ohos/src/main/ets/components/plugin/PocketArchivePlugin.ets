import {
  FlutterPlugin,
  FlutterPluginBinding,
  MethodCall,
  MethodCallHandler,
  MethodChannel,
  MethodResult,
} from '@ohos/flutter_ohos';
import { util } from '@kit.ArkTS';
import pocketArchiveNapi, { NativeExtractOutcome } from 'libpocket_archive_napi.so';

const CHANNEL_NAME: string = 'dev.pocketjs/pocket_archive';
const MAX_ARGUMENT_BYTES: number = 1 << 20;
const MAX_INT64_BIGINT: bigint = 9223372036854775807n;

interface ExtractErrorDetails {
  nativeStatus?: number;
  exception?: string;
}

function utf8ByteLength(value: string): number {
  const encoder = new util.TextEncoder();
  return encoder.encodeInto(value).byteLength;
}

function isRootSlashOnly(pathValue: string): boolean {
  if (pathValue.length === 0) {
    return true;
  }
  for (let i = 0; i < pathValue.length; i++) {
    if (pathValue.charAt(i) !== '/') {
      return false;
    }
  }
  return true;
}

function parsePositiveQuota(raw: Object | number | bigint | null | undefined): number | bigint | null {
  if (typeof raw === 'bigint') {
    if (raw > 0n && raw <= MAX_INT64_BIGINT) {
      return raw;
    }
    return null;
  }
  if (typeof raw === 'number') {
    if (Number.isFinite(raw) && Number.isSafeInteger(raw) && raw > 0) {
      return raw;
    }
    return null;
  }
  return null;
}

/** File-path transport from Flutter OHOS to the shared Pocket archive C++/7z core. */
export default class PocketArchivePlugin implements FlutterPlugin, MethodCallHandler {
  private channel: MethodChannel | null = null;
  private detached: boolean = false;
  private extractionChain: Promise<void> = Promise.resolve();

  getUniqueClassName(): string {
    return 'PocketArchivePlugin';
  }

  onAttachedToEngine(binding: FlutterPluginBinding): void {
    this.detached = false;
    this.channel = new MethodChannel(binding.getBinaryMessenger(), CHANNEL_NAME);
    this.channel.setMethodCallHandler(this);
  }

  onDetachedFromEngine(_binding: FlutterPluginBinding): void {
    this.detached = true;
    if (this.channel !== null) {
      this.channel.setMethodCallHandler(null);
      this.channel = null;
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method !== 'extract') {
      result.notImplemented();
      return;
    }
    if (this.detached) {
      result.error('archive_unavailable', 'archive extraction is unavailable', null);
      return;
    }
    if (call.args === null || call.args === undefined || typeof call.args !== 'object') {
      result.error('invalid_argument', 'extract expects an argument map', null);
      return;
    }

    const rawArchive: Object | string | null | undefined = call.argument('archivePath');
    const rawDestination: Object | string | null | undefined = call.argument('destinationPath');
    const rawPassword: Object | string | null | undefined = call.argument('password');
    const rawQuota: Object | number | bigint | null | undefined = call.argument('maxOutputBytes');

    let password: string | null = null;
    if (rawPassword !== null && rawPassword !== undefined) {
      if (typeof rawPassword !== 'string') {
        result.error('invalid_argument', 'password must be a string or null', null);
        return;
      }
      password = rawPassword.length > 0 ? rawPassword : null;
    }

    const quota = parsePositiveQuota(rawQuota);
    if (
      typeof rawArchive !== 'string' ||
      typeof rawDestination !== 'string' ||
      rawArchive.length === 0 ||
      rawDestination.length === 0 ||
      !rawArchive.startsWith('/') ||
      !rawDestination.startsWith('/') ||
      isRootSlashOnly(rawDestination) ||
      rawArchive.indexOf('\u0000') >= 0 ||
      rawDestination.indexOf('\u0000') >= 0 ||
      (password !== null && password.indexOf('\u0000') >= 0) ||
      quota === null ||
      rawArchive.length > MAX_ARGUMENT_BYTES ||
      rawDestination.length > MAX_ARGUMENT_BYTES ||
      (password !== null && password.length > MAX_ARGUMENT_BYTES)
    ) {
      result.error(
        'invalid_argument',
        'archivePath and destinationPath must be absolute, non-root, NUL-free strings, and maxOutputBytes must be a positive integer',
        null
      );
      return;
    }

    if (
      utf8ByteLength(rawArchive) > MAX_ARGUMENT_BYTES ||
      utf8ByteLength(rawDestination) > MAX_ARGUMENT_BYTES ||
      (password !== null && utf8ByteLength(password) > MAX_ARGUMENT_BYTES)
    ) {
      result.error('invalid_argument', 'archive arguments exceed the supported size', null);
      return;
    }

    const archivePath: string = rawArchive;
    const destinationPath: string = rawDestination;
    const passwordValue: string | null = password;
    const maxOutputBytes: number | bigint = quota;

    this.extractionChain = this.extractionChain.then(async (): Promise<void> => {
      if (this.detached) {
        result.error('archive_unavailable', 'archive extraction is unavailable', null);
        return;
      }
      try {
        const outcome: NativeExtractOutcome = await pocketArchiveNapi.extractAsync(
          archivePath,
          destinationPath,
          maxOutputBytes,
          passwordValue
        );
        if (outcome.status === 0) {
          result.success(null);
        } else {
          const message: string =
            outcome.message.length > 0 ? outcome.message : 'native archive extraction failed';
          const details: ExtractErrorDetails = { nativeStatus: outcome.status };
          result.error('archive_extract_failed', message, details);
        }
      } catch (err) {
        const errorMessage: string =
          err instanceof Error && err.message.length > 0
            ? err.message
            : 'native archive extraction failed';
        const details: ExtractErrorDetails = { exception: 'NapiInvokeError' };
        result.error('archive_extract_failed', errorMessage, details);
      }
    });
  }
}
