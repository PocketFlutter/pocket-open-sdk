import common from '@ohos.app.ability.common';
import dataPreferences from '@ohos.data.preferences';
import formBindingData from '@ohos.app.form.formBindingData';
import formProvider from '@ohos.app.form.formProvider';
import notificationManager from '@ohos.notificationManager';
import { MethodCall, MethodChannel, MethodResult } from '@ohos/flutter_ohos';

export interface QueuedWidgetAction {
  id: string;
  href: string;
  source: string;
  timestampMs: number;
}

export interface SurfaceQuadState {
  surfaceHandle: number;
  x: number;
  y: number;
  width: number;
  height: number;
  clipX: number;
  clipY: number;
  clipWidth: number;
  clipHeight: number;
  radius: number;
  visible: boolean;
  interactive: boolean;
}

/**
 * Shared persistence & event coordinator callable by HarmonyOS FormExtensionAbility
 * cards and `com.pocketnexus.host/surfaces` host synchronization.
 */
export class PocketSurfaceBridgeStore {
  static readonly PREFS_NAME: string = 'dev.pocketjs.surfaces';
  static readonly SNAPSHOT_KEY: string = 'snapshot_v1';
  static readonly FORM_IDS_KEY: string = 'form_ids_v1';
  static readonly PENDING_ACTIONS_KEY: string = 'pending_actions_v1';
  private static readonly MAX_QUEUED_ACTIONS: number = 32;

  static liveSurfaceChannel: MethodChannel | null = null;
  static incomingUriHook: ((uri: string) => void) | null = null;

  static async readLatestSnapshotJson(context: common.Context): Promise<string | null> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const raw = await prefs.get(PocketSurfaceBridgeStore.SNAPSHOT_KEY, '');
      const text = typeof raw === 'string' ? raw : '';
      return text.length > 0 ? text : null;
    } catch (_) {
      return null;
    }
  }

  static async registerFormId(context: common.Context, formId: string): Promise<void> {
    if (!formId || formId.trim().length === 0) {
      return;
    }
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const existingRaw = await prefs.get(PocketSurfaceBridgeStore.FORM_IDS_KEY, '[]');
      const ids: Array<string> = JSON.parse(typeof existingRaw === 'string' ? existingRaw : '[]') as Array<string>;
      if (!ids.includes(formId)) {
        ids.push(formId);
        await prefs.put(PocketSurfaceBridgeStore.FORM_IDS_KEY, JSON.stringify(ids));
        await prefs.flush();
      }
    } catch (_) {
      // Best-effort FormExtension registration.
    }
  }

  static async unregisterFormId(context: common.Context, formId: string): Promise<void> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const existingRaw = await prefs.get(PocketSurfaceBridgeStore.FORM_IDS_KEY, '[]');
      const ids: Array<string> = (JSON.parse(typeof existingRaw === 'string' ? existingRaw : '[]') as Array<string>)
        .filter((item: string) => item !== formId);
      await prefs.put(PocketSurfaceBridgeStore.FORM_IDS_KEY, JSON.stringify(ids));
      await prefs.flush();
    } catch (_) {
      // Best-effort FormExtension cleanup.
    }
  }

  static async enqueueWidgetAction(
    context: common.Context,
    id: string,
    href: string,
    source: string = 'ohos-form',
  ): Promise<void> {
    const cleanId = id.trim();
    const cleanHref = href.trim();
    if (cleanId.length === 0 || cleanHref.length === 0) {
      return;
    }
    const timestampMs = Date.now();
    const channel = PocketSurfaceBridgeStore.liveSurfaceChannel;
    if (channel !== null) {
      const payload = new Map<string, Object>();
      payload.set('id', cleanId);
      payload.set('href', cleanHref);
      payload.set('source', source);
      payload.set('timestampMs', timestampMs);
      channel.invokeMethod('onWidgetAction', payload, {
        success: (reply: Object): void => {
          if (reply !== true) {
            PocketSurfaceBridgeStore.persistAction(context, cleanId, cleanHref, source, timestampMs);
          }
        },
        error: (): void => {
          PocketSurfaceBridgeStore.persistAction(context, cleanId, cleanHref, source, timestampMs);
        },
        notImplemented: (): void => {
          PocketSurfaceBridgeStore.persistAction(context, cleanId, cleanHref, source, timestampMs);
        },
      });
      if (PocketSurfaceBridgeStore.incomingUriHook !== null) {
        PocketSurfaceBridgeStore.incomingUriHook(cleanHref);
      }
      return;
    }
    await PocketSurfaceBridgeStore.persistAction(context, cleanId, cleanHref, source, timestampMs);
  }

  private static async persistAction(
    context: common.Context,
    id: string,
    href: string,
    source: string,
    timestampMs: number,
  ): Promise<void> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const raw = await prefs.get(PocketSurfaceBridgeStore.PENDING_ACTIONS_KEY, '[]');
      let parsed: Array<QueuedWidgetAction> = [];
      try {
        parsed = JSON.parse(typeof raw === 'string' ? raw : '[]') as Array<QueuedWidgetAction>;
      } catch (_) {
        parsed = [];
      }
      const trimmed = parsed.slice(Math.max(0, parsed.length - (PocketSurfaceBridgeStore.MAX_QUEUED_ACTIONS - 1)));
      trimmed.push({ id, href, source, timestampMs });
      await prefs.put(PocketSurfaceBridgeStore.PENDING_ACTIONS_KEY, JSON.stringify(trimmed));
      await prefs.flush();
    } catch (_) {
      // Ignore storage failures in restricted contexts.
    }
  }

  static async drainPendingActions(context: common.Context): Promise<Array<Map<string, Object>>> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const raw = await prefs.get(PocketSurfaceBridgeStore.PENDING_ACTIONS_KEY, '');
      const rawText = typeof raw === 'string' ? raw : '';
      if (rawText.length === 0) {
        return [];
      }
      await prefs.delete(PocketSurfaceBridgeStore.PENDING_ACTIONS_KEY);
      await prefs.flush();
      const parsed = JSON.parse(rawText) as Array<QueuedWidgetAction>;
      const out: Array<Map<string, Object>> = [];
      for (const entry of parsed) {
        const cleanId = (entry.id ?? '').trim();
        const cleanHref = (entry.href ?? '').trim();
        if (cleanId.length === 0 || cleanHref.length === 0) {
          continue;
        }
        const item = new Map<string, Object>();
        item.set('id', cleanId);
        item.set('href', cleanHref);
        item.set('source', entry.source ?? 'ohos-form');
        item.set('timestampMs', typeof entry.timestampMs === 'number' ? entry.timestampMs : Date.now());
        out.push(item);
      }
      return out;
    } catch (_) {
      return [];
    }
  }
}

/**
 * Handles `com.pocketnexus.host/surfaces` including Form Kit snapshots,
 * ongoing Live View notifications, and `SURFACE_QUAD` slot lifecycle coordination.
 */
export class PocketSurfaceBridgeHandler {
  private static readonly LIVE_NOTIFICATION_ID: number = 48192;

  private readonly contextProvider: () => common.Context | null;
  private channel: MethodChannel | null = null;
  private configuredAppGroupId: string | null = null;
  private readonly activeSurfaceQuads: Map<number, SurfaceQuadState> = new Map<number, SurfaceQuadState>();

  constructor(contextProvider: () => common.Context | null) {
    this.contextProvider = contextProvider;
  }

  attach(channel: MethodChannel, onIncomingUri: (uri: string) => void): void {
    this.channel = channel;
    PocketSurfaceBridgeStore.incomingUriHook = onIncomingUri;
  }

  detach(): void {
    if (PocketSurfaceBridgeStore.liveSurfaceChannel === this.channel) {
      PocketSurfaceBridgeStore.liveSurfaceChannel = null;
    }
    this.activeSurfaceQuads.clear();
    this.channel = null;
  }

  async handleMethodCall(call: MethodCall, result: MethodResult): Promise<void> {
    const context = this.contextProvider();
    if (context === null) {
      result.error('surface_no_context', 'Application context is unavailable', null);
      return;
    }
    switch (call.method) {
      case 'configureSurfaces': {
        this.configuredAppGroupId = this.readStringArg(call, 'appGroupId');
        PocketSurfaceBridgeStore.liveSurfaceChannel = this.channel;
        const reply = new Map<string, Object | null>();
        reply.set('configured', true);
        reply.set('ecosystem', 'ohos');
        reply.set('appGroupId', this.configuredAppGroupId);
        result.success(reply);
        return;
      }
      case 'disableSurfaces': {
        if (PocketSurfaceBridgeStore.liveSurfaceChannel === this.channel) {
          PocketSurfaceBridgeStore.liveSurfaceChannel = null;
        }
        this.activeSurfaceQuads.clear();
        result.success(null);
        return;
      }
      case 'getSurfaceStatus': {
        const groupId = this.readStringArg(call, 'appGroupId') ?? this.configuredAppGroupId;
        const counts = await this.inspectStoredCounts(context);
        let notificationsEnabled = false;
        try {
          notificationsEnabled = await notificationManager.isNotificationEnabled();
        } catch (_) {
          notificationsEnabled = false;
        }
        const reply = new Map<string, Object | null>();
        reply.set('available', true);
        reply.set('ecosystem', 'ohos');
        reply.set('appGroupId', groupId);
        reply.set('supportsWidgets', counts.formCount > 0);
        reply.set('supportsLiveActivities', notificationsEnabled);
        reply.set('watchPaired', false);
        reply.set('pendingActionCount', counts.pendingCount);
        reply.set('activeSurfaceQuadCount', this.activeSurfaceQuads.size);
        result.success(reply);
        return;
      }
      case 'publishSnapshot': {
        const snapshotJson = this.readStringArg(call, 'snapshotJson');
        if (snapshotJson === null || snapshotJson.trim().length === 0) {
          const emptyReply = new Map<string, Object>();
          emptyReply.set('published', false);
          emptyReply.set('reloadedWidgets', false);
          emptyReply.set('reason', 'missing_snapshot_json');
          result.success(emptyReply);
          return;
        }
        const reloaded = await this.persistAndReloadForms(context, snapshotJson);
        const reply = new Map<string, Object>();
        reply.set('published', true);
        reply.set('reloadedWidgets', reloaded);
        reply.set('pushedWatchContext', false);
        result.success(reply);
        return;
      }
      case 'upsertLiveActivity': {
        const title = (this.readStringArg(call, 'title') ?? '').trim();
        if (title.length === 0) {
          const invalidReply = new Map<string, Object>();
          invalidReply.set('active', false);
          invalidReply.set('reason', 'invalid_title');
          result.success(invalidReply);
          return;
        }
        const activityId = this.readStringArg(call, 'activityId') ?? 'default';
        const subtitle = (this.readStringArg(call, 'subtitle') ?? '').trim();
        const badge = (this.readStringArg(call, 'leadingBadge') ?? '').trim();
        const metric = (this.readStringArg(call, 'trailingMetric') ?? '').trim();
        const reason = await this.publishOngoingNotification(title, subtitle, badge, metric);
        const reply = new Map<string, Object>();
        if (reason === null) {
          reply.set('active', true);
          reply.set('activityId', activityId);
        } else {
          reply.set('active', false);
          reply.set('reason', reason);
        }
        result.success(reply);
        return;
      }
      case 'endLiveActivity': {
        try {
          await notificationManager.cancel(PocketSurfaceBridgeHandler.LIVE_NOTIFICATION_ID);
        } catch (_) {
          // Ignore if no ongoing notification was active.
        }
        const reply = new Map<string, Object>();
        reply.set('active', false);
        result.success(reply);
        return;
      }
      case 'drainPendingActions': {
        const drained = await PocketSurfaceBridgeStore.drainPendingActions(context);
        const reply = new Map<string, Object>();
        reply.set('actions', drained);
        result.success(reply);
        return;
      }
      case 'syncSurfaceQuad': {
        const handle = this.readNumberArg(call, 'surfaceHandle', -1);
        if (handle < 0) {
          result.error('surface_invalid_handle', 'surfaceHandle must be non-negative', null);
          return;
        }
        const x = this.readNumberArg(call, 'x', 0);
        const y = this.readNumberArg(call, 'y', 0);
        const width = this.readNumberArg(call, 'width', 0);
        const height = this.readNumberArg(call, 'height', 0);
        const state: SurfaceQuadState = {
          surfaceHandle: handle,
          x,
          y,
          width,
          height,
          clipX: this.readNumberArg(call, 'clipX', x),
          clipY: this.readNumberArg(call, 'clipY', y),
          clipWidth: this.readNumberArg(call, 'clipWidth', width),
          clipHeight: this.readNumberArg(call, 'clipHeight', height),
          radius: this.readNumberArg(call, 'radius', 0),
          visible: this.readBoolArg(call, 'visible', width > 0 && height > 0),
          interactive: this.readBoolArg(call, 'interactive', true),
        };
        this.activeSurfaceQuads.set(handle, state);
        const reply = new Map<string, Object>();
        reply.set('synced', true);
        reply.set('surfaceHandle', handle);
        reply.set('visible', state.visible);
        result.success(reply);
        return;
      }
      case 'releaseSurfaceQuad': {
        const handle = this.readNumberArg(call, 'surfaceHandle', -1);
        const removed = this.activeSurfaceQuads.delete(handle);
        const reply = new Map<string, Object>();
        reply.set('released', removed);
        reply.set('surfaceHandle', handle);
        result.success(reply);
        return;
      }
      default:
        result.notImplemented();
    }
  }

  private async inspectStoredCounts(context: common.Context): Promise<{ pendingCount: number; formCount: number }> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      const pendingRaw = await prefs.get(PocketSurfaceBridgeStore.PENDING_ACTIONS_KEY, '[]');
      const formRaw = await prefs.get(PocketSurfaceBridgeStore.FORM_IDS_KEY, '[]');
      const pending = JSON.parse(typeof pendingRaw === 'string' ? pendingRaw : '[]') as Array<Object>;
      const forms = JSON.parse(typeof formRaw === 'string' ? formRaw : '[]') as Array<string>;
      return { pendingCount: pending.length, formCount: forms.length };
    } catch (_) {
      return { pendingCount: 0, formCount: 0 };
    }
  }

  private async persistAndReloadForms(context: common.Context, snapshotJson: string): Promise<boolean> {
    try {
      const prefs = await dataPreferences.getPreferences(context, PocketSurfaceBridgeStore.PREFS_NAME);
      await prefs.put(PocketSurfaceBridgeStore.SNAPSHOT_KEY, snapshotJson);
      await prefs.flush();
      const formRaw = await prefs.get(PocketSurfaceBridgeStore.FORM_IDS_KEY, '[]');
      const formIds = JSON.parse(typeof formRaw === 'string' ? formRaw : '[]') as Array<string>;
      if (formIds.length === 0) {
        return false;
      }
      const binding = formBindingData.createFormBindingData(snapshotJson);
      let updatedAny = false;
      for (const formId of formIds) {
        try {
          await formProvider.updateForm(formId, binding);
          updatedAny = true;
        } catch (_) {
          // Form card may have been removed from home screen.
        }
      }
      return updatedAny;
    } catch (_) {
      return false;
    }
  }

  private async publishOngoingNotification(
    title: string,
    subtitle: string,
    badge: string,
    metric: string,
  ): Promise<string | null> {
    try {
      const enabled = await notificationManager.isNotificationEnabled();
      if (!enabled) {
        return 'notifications_disabled';
      }
      const parts: Array<string> = [badge, title, metric].filter((item: string) => item.length > 0);
      const displayTitle = parts.join(' · ');
      await notificationManager.publish({
        id: PocketSurfaceBridgeHandler.LIVE_NOTIFICATION_ID,
        isOngoing: true,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: displayTitle,
            text: subtitle.length > 0 ? subtitle : title,
          },
        },
      });
      return null;
    } catch (_) {
      return 'ongoing_notifications_unavailable';
    }
  }

  private readStringArg(call: MethodCall, key: string): string | null {
    const val: Object | null = call.argument(key);
    return typeof val === 'string' ? val : null;
  }

  private readNumberArg(call: MethodCall, key: string, fallback: number): number {
    const val: Object | null = call.argument(key);
    return typeof val === 'number' && Number.isFinite(val) ? val : fallback;
  }

  private readBoolArg(call: MethodCall, key: string, fallback: boolean): boolean {
    const val: Object | null = call.argument(key);
    return typeof val === 'boolean' ? val : fallback;
  }
}
