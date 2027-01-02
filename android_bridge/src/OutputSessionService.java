package io.github.rikkachunibyo.rayliminal;

import android.app.Notification;
import android.app.NotificationChannel;
import android.app.NotificationManager;
import android.app.PendingIntent;
import android.app.Service;
import android.content.Intent;
import android.os.Build;
import android.os.IBinder;
import android.os.PowerManager;
import android.util.Log;

/** Retains an active wired display session while the phone UI is in the background. */
public final class OutputSessionService extends Service {
    static final String STOP = "stop";
    private static final String CHANNEL = "external-output";
    private PowerManager.WakeLock wakeLock;

    @Override public int onStartCommand(Intent intent, int flags, int startId) {
        if (intent != null && STOP.equals(intent.getAction())) {
            // A newer start keeps the service running.
            stopSelf(startId);
            return START_NOT_STICKY;
        }
        try {
            Notification.Builder notification;
            if (Build.VERSION.SDK_INT >= 26) {
                getSystemService(NotificationManager.class).createNotificationChannel(
                        new NotificationChannel(CHANNEL, "RayLiminal external display",
                                NotificationManager.IMPORTANCE_LOW));
                notification = new Notification.Builder(this, CHANNEL);
            } else {
                notification = new Notification.Builder(this);
            }
            Intent open = getPackageManager().getLaunchIntentForPackage(getPackageName());
            if (open != null) {
                notification.setContentIntent(PendingIntent.getActivity(this, 0, open,
                        PendingIntent.FLAG_IMMUTABLE | PendingIntent.FLAG_UPDATE_CURRENT));
            }
            startForeground(1, notification.setSmallIcon(android.R.drawable.ic_menu_view)
                    .setContentTitle("RayLiminal")
                    .setContentText("External display session active")
                    .setOngoing(true).build());
            if (wakeLock == null) {
                wakeLock = getSystemService(PowerManager.class).newWakeLock(
                        PowerManager.PARTIAL_WAKE_LOCK, "RayLiminal:ExternalOutput");
                wakeLock.acquire();
            }
        } catch (RuntimeException error) {
            Log.w("RayLiminal", "Could not retain the external display session", error);
            stopSelf();
        }
        return START_NOT_STICKY;
    }

    @Override public IBinder onBind(Intent intent) {
        return null;
    }

    @Override public void onDestroy() {
        if (wakeLock != null && wakeLock.isHeld()) wakeLock.release();
        super.onDestroy();
    }
}
