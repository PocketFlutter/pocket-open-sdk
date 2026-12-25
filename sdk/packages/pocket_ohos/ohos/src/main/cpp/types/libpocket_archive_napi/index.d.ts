export interface NativeExtractOutcome {
  readonly status: number;
  readonly message: string;
}

export interface PocketArchiveNapiBindings {
  extractAsync(
    archivePath: string,
    destinationPath: string,
    maxOutputBytes: number | bigint,
    password: string | null
  ): Promise<NativeExtractOutcome>;
}

export function extractAsync(
  archivePath: string,
  destinationPath: string,
  maxOutputBytes: number | bigint,
  password: string | null
): Promise<NativeExtractOutcome>;

declare const pocketArchiveNapi: PocketArchiveNapiBindings;

export default pocketArchiveNapi;
