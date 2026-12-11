// SPDX-License-Identifier: Apache-2.0
package org.cinemaaccesslab.inkino;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.content.pm.ServiceInfo;
import android.os.Binder;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;

/**
 * Owns the {@link PlaybackSession}, so a session keeps running when Android destroys the player
 * screen, and gives it a user-visible foreground lifetime while it listens.
 *
 * <p>The player screen binds to the service to find or create the session. Listening must start
 * while the player is visible and RECORD_AUDIO is already granted, because Android restricts
 * microphone foreground services created from the background. The session ends when the player is
 * closed, when Stop is pressed in the notification, or when the app is removed from the recent
 * apps. It does not survive the process being killed.
 */
public final class SessionForegroundService extends Service {
    public static final String ACTION_START = "org.cinemaaccesslab.inkino.SESSION_START";
    public static final String ACTION_STOP = "org.cinemaaccesslab.inkino.SESSION_STOP";
    public static final String ACTION_STOP_UI = "org.cinemaaccesslab.inkino.SESSION_STOP_UI";
    private static final String CHANNEL = "in_kino_active";
    private static final int NOTIFICATION_ID = 4201;

    /** Gives the player screen, in the same process, direct access to the service. */
    final class LocalBinder extends Binder {
        SessionForegroundService service() {
            return SessionForegroundService.this;
        }
    }

    private final IBinder binder = new LocalBinder();
    private PlaybackSession session;
    private PowerManager.WakeLock wakeLock;
    private boolean inForeground;

    private final PlaybackSession.Hooks hooks =
            new PlaybackSession.Hooks() {
                @Override
                public void enterForeground() {
                    Intent start =
                            new Intent(
                                            SessionForegroundService.this,
                                            SessionForegroundService.class)
                                    .setAction(ACTION_START);
                    startForegroundService(start);
                }

                @Override
                public void leaveForeground() {
                    leaveForegroundState();
                }
            };

    @Override
    public void onCreate() {
        super.onCreate();
        NotificationManager manager = (NotificationManager) getSystemService(NOTIFICATION_SERVICE);
        manager.createNotificationChannel(
                new NotificationChannel(
                        CHANNEL,
                        getString(R.string.notification_channel),
                        NotificationManager.IMPORTANCE_LOW));
    }

    /** The running session, or null. */
    PlaybackSession session() {
        return session;
    }

    /** The session for these tracks: the running one if it matches, otherwise a new one. */
    PlaybackSession openSession(String key) {
        if (session != null && session.key().equals(key)) return session;
        endSession();
        session = new PlaybackSession(this, hooks, key);
        return session;
    }

    /** Ends the running session, if there is one, and leaves the foreground. */
    void endSession() {
        if (session != null) {
            session.release();
            session = null;
        }
        leaveForegroundState();
    }

    @Override
    public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && ACTION_STOP.equals(intent.getAction())) {
            // Notification Stop ends the session and closes the player screen, if it is open.
            endSession();
            sendBroadcast(new Intent(ACTION_STOP_UI).setPackage(getPackageName()));
            stopSelf();
            return START_NOT_STICKY;
        }
        // startForegroundService() requires startForeground(), even if the session has stopped
        // listening in the meantime. In that case it leaves the foreground straight away.
        enterForegroundState();
        if (session == null || !session.isListening()) leaveForegroundState();
        return START_NOT_STICKY;
    }

    private void enterForegroundState() {
        Intent open =
                new Intent(this, MainActivity.class)
                        .setFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP | Intent.FLAG_ACTIVITY_CLEAR_TOP);
        PendingIntent view =
                PendingIntent.getActivity(
                        this,
                        0,
                        open,
                        PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Intent stop = new Intent(this, SessionForegroundService.class).setAction(ACTION_STOP);
        PendingIntent stopAction =
                PendingIntent.getService(
                        this,
                        1,
                        stop,
                        PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT);
        Notification notification =
                new Notification.Builder(this, CHANNEL)
                        .setSmallIcon(R.drawable.ic_stat_sync)
                        .setContentTitle(getString(R.string.notification_title))
                        .setContentText(getString(R.string.notification_text))
                        .setContentIntent(view)
                        .addAction(
                                new Notification.Action.Builder(
                                                android.R.drawable.ic_media_pause,
                                                getString(R.string.action_stop_sync),
                                                stopAction)
                                        .build())
                        .setCategory(Notification.CATEGORY_SERVICE)
                        .setOngoing(true)
                        .build();
        if (Build.VERSION.SDK_INT >= 30) {
            startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
                            | ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
        } else if (Build.VERSION.SDK_INT >= 29) {
            // The explicit microphone foreground-service type was added in API 30.
            startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK);
        } else {
            startForeground(NOTIFICATION_ID, notification);
        }
        inForeground = true;
        if (wakeLock == null) {
            PowerManager power = (PowerManager) getSystemService(POWER_SERVICE);
            wakeLock = power.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "InKino:LiveSession");
            wakeLock.setReferenceCounted(false);
            wakeLock.acquire();
        }
    }

    /**
     * Removes the notification and the wake lock. The service stays alive while the player screen
     * is bound to it, and stops when it unbinds.
     */
    private void leaveForegroundState() {
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        wakeLock = null;
        if (inForeground) {
            stopForeground(STOP_FOREGROUND_REMOVE);
            inForeground = false;
        }
        stopSelf();
    }

    @Override
    public void onTaskRemoved(Intent rootIntent) {
        // Swiping the app away from the recent apps ends the screening.
        endSession();
        super.onTaskRemoved(rootIntent);
    }

    @Override
    public void onDestroy() {
        endSession();
        super.onDestroy();
    }

    @Override
    public IBinder onBind(Intent intent) {
        return binder;
    }
}
