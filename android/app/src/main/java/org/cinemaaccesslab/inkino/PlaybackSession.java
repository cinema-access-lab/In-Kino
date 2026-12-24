// SPDX-License-Identifier: Apache-2.0
package org.cinemaaccesslab.inkino;

import android.content.Context;
import android.content.Intent;
import android.media.AudioAttributes;
import android.media.AudioDeviceCallback;
import android.media.AudioDeviceInfo;
import android.media.AudioFormat;
import android.media.AudioManager;
import android.media.AudioRecord;
import android.media.MediaPlayer;
import android.media.MediaRecorder;
import android.media.PlaybackParams;
import android.net.Uri;
import android.os.Build;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.os.VibrationEffect;
import android.os.Vibrator;
import android.util.Log;

import org.cinemaaccesslab.inkino.core.AudioRing;
import org.cinemaaccesslab.inkino.core.FingerprintReference;
import org.cinemaaccesslab.inkino.core.LandmarkExtractor;
import org.cinemaaccesslab.inkino.core.LandmarkMatcher;
import org.cinemaaccesslab.inkino.core.PlaybackTimelinePolicy;
import org.cinemaaccesslab.inkino.core.SyncClock;
import org.cinemaaccesslab.inkino.subtitles.SubtitleTimeline;
import org.cinemaaccesslab.inkino.ui.CinemaUi;

import java.io.File;
import java.io.IOException;
import java.io.InputStream;
import java.io.InputStreamReader;
import java.nio.charset.StandardCharsets;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.atomic.AtomicBoolean;

/**
 * One film session: live microphone, spectral landmarks, the two-confirmation film clock,
 * headphones-only AD playback, and the current subtitle. It lives in {@link
 * SessionForegroundService}, so it keeps running when the player screen is closed by Android, and
 * the player screen only shows it.
 *
 * <p>All methods must be called on the main thread. Experimental: not safe for audience-facing
 * accessibility delivery.
 */
final class PlaybackSession {
    /** What the service does for the session: keep the process in the foreground, or stop. */
    interface Hooks {
        /** Starts the foreground service. Throws when Android refuses it. */
        void enterForeground();

        void leaveForeground();
    }

    /** The visible player screen, if there is one. */
    interface Host {
        /** The fingerprint is loaded; the screen should start listening if it is visible. */
        void onReadyToListen();

        void onMessage(String message);
    }

    private static final String TAG = "InKinoSession";
    static final int AUDIO_SR = 44100;
    private static final int WINDOW_SECONDS = 8, INPUT_SAMPLES = AUDIO_SR * WINDOW_SECONDS;
    private static final long ROUTE_TIMEOUT_MS = 2400;

    private final Context context;
    private final Hooks hooks;
    private final String key;
    private final Handler handler = new Handler(Looper.getMainLooper());
    private final ExecutorService background = Executors.newSingleThreadExecutor();
    private final AtomicBoolean analysisBusy = new AtomicBoolean(false);
    private Host host;
    private boolean loaded, released;
    private String title;
    private boolean hasAd, hasSubtitles;

    private volatile boolean listening = false;
    private volatile int sessionGeneration = 0;
    private volatile FingerprintReference reference;
    private volatile LandmarkMatcher matcher;
    private SyncClock clock;
    private final Object clockGuard = new Object();
    private AudioRing ring;
    private Thread captureThread;
    private long sessionStartNanos;
    private int observedLockGeneration = 0;
    private SyncClock.State lastSyncState = null;

    private MediaPlayer adPlayer;
    private boolean adPrepared, adPrimed, adSeeking, adTestActive;
    private float appliedPlaybackRate = 1.0f;
    private long adLargeDivergenceSinceMs = 0, adSeekingSinceMs;
    // Never unmute until Android reports the *actual* output as approved headphones.
    private boolean actualOutputVerified = false;
    private long routeVerificationStartedMs = 0;
    private final Runnable stopAdTestRunnable =
            () -> stopAdTest("AD test finished after 10 seconds");
    private boolean adEnabled = true;

    private volatile SubtitleTimeline subtitleTimeline;
    // Shifts in milliseconds; positive means earlier. Settings holds the lasting default, the
    // player adds a temporary shift for this screening on top.
    private final int settingsAdShiftMs, settingsSubtitleShiftMs;
    private int sessionAdShiftMs, sessionSubtitleShiftMs;

    // What the player screen shows.
    private String statusText;
    private CinemaUi.Tone statusTone = CinemaUi.Tone.NEUTRAL;
    private String lastClockStatus = "";
    private String timeText = formatTime(Double.NaN);
    private String currentCue = "";
    private String routeText = "";
    private boolean routeWarning = true;
    private String latestDetails = "No match yet";
    private String metricsText = "No microphone match yet.";
    private String outputDiagnosticsText = "Actual output: not playing";
    private String adStatusText = "AD: no audio loaded";
    private String adProgressText = "AD playback position: --";
    private final StringBuilder log =
            new StringBuilder(
                    "elapsed_s,state,film_s,best_votes,margin_ratio,ad_position_ms,details\n");

    private final AudioDeviceCallback devicesCallback =
            new AudioDeviceCallback() {
                @Override
                public void onAudioDevicesAdded(AudioDeviceInfo[] devices) {
                    handler.post(PlaybackSession.this::verifyHeadphones);
                }

                @Override
                public void onAudioDevicesRemoved(AudioDeviceInfo[] devices) {
                    handler.post(PlaybackSession.this::verifyHeadphones);
                }
            };

    PlaybackSession(Context context, Hooks hooks, String key) {
        this.context = context;
        this.hooks = hooks;
        this.key = key;
        statusText = context.getString(R.string.player_preparing);
        settingsAdShiftMs = CinemaPreferences.get(context).getInt(CinemaPreferences.AD_SHIFT_MS, 0);
        settingsSubtitleShiftMs =
                CinemaPreferences.get(context).getInt(CinemaPreferences.SUBTITLE_SHIFT_MS, 0);
        audio().registerAudioDeviceCallback(devicesCallback, handler);
        verifyHeadphones();
        handler.post(ticker);
    }

    /**
     * Identifies the tracks a player intent asks for, so a recreated player screen can find its
     * running session. Null when the intent names no film.
     */
    static String keyFor(Intent intent) {
        if (intent == null) return null;
        String[] extras =
                intent.hasExtra(MainActivity.EXTRA_FINGERPRINT_URI)
                        ? new String[] {
                            MainActivity.EXTRA_FINGERPRINT_URI,
                            MainActivity.EXTRA_AD_URI,
                            MainActivity.EXTRA_SDH_URI
                        }
                        : new String[] {
                            MainActivity.EXTRA_FINGERPRINT_PATH,
                            MainActivity.EXTRA_AD_PATH,
                            MainActivity.EXTRA_SDH_PATH
                        };
        if (intent.getStringExtra(extras[0]) == null) return null;
        StringBuilder key = new StringBuilder();
        for (String extra : extras) key.append(intent.getStringExtra(extra)).append('\n');
        return key.toString();
    }

    String key() {
        return key;
    }

    void attach(Host host) {
        this.host = host;
    }

    /** Returns false when another player screen has taken over the session in the meantime. */
    boolean detach(Host host) {
        if (this.host != host) return false;
        this.host = null;
        return true;
    }

    private void message(String text) {
        if (host != null) host.onMessage(text);
        else Log.i(TAG, text);
    }

    private AudioManager audio() {
        return (AudioManager) context.getSystemService(Context.AUDIO_SERVICE);
    }

    // ---- Loading ----

    boolean isLoaded() {
        return loaded;
    }

    /** Loads the tracks a player intent names. Call once, before attaching a host. */
    void load(Intent intent) {
        loaded = true;
        if (intent.hasExtra(MainActivity.EXTRA_FINGERPRINT_URI)) {
            String fp = intent.getStringExtra(MainActivity.EXTRA_FINGERPRINT_URI);
            String ad = intent.getStringExtra(MainActivity.EXTRA_AD_URI);
            String sdh = intent.getStringExtra(MainActivity.EXTRA_SDH_URI);
            hasAd = ad != null;
            hasSubtitles = sdh != null;
            loadFingerprint(Uri.parse(fp));
            if (sdh != null) loadSubtitles(Uri.parse(sdh));
            if (ad != null) loadAd(Uri.parse(ad));
            return;
        }
        hasAd = intent.hasExtra(MainActivity.EXTRA_AD_PATH);
        hasSubtitles = intent.hasExtra(MainActivity.EXTRA_SDH_PATH);
        // Only app-private paths provided by our own non-exported Activity are accepted.
        try {
            String base =
                    new File(context.getFilesDir(), "packages").getCanonicalPath() + File.separator;
            String name = intent.getStringExtra(MainActivity.EXTRA_TITLE);
            if (name != null && !name.isEmpty()) title = name;
            for (String extra :
                    new String[] {
                        MainActivity.EXTRA_FINGERPRINT_PATH,
                        MainActivity.EXTRA_SDH_PATH,
                        MainActivity.EXTRA_AD_PATH
                    }) {
                String path = intent.getStringExtra(extra);
                if (path == null) continue;
                File f = new File(path);
                if (!f.getCanonicalPath().startsWith(base) || !f.isFile())
                    throw new IOException("Invalid package file");
                Uri uri = Uri.fromFile(f);
                if (extra.equals(MainActivity.EXTRA_FINGERPRINT_PATH)) loadFingerprint(uri);
                else if (extra.equals(MainActivity.EXTRA_SDH_PATH)) loadSubtitles(uri);
                else loadAd(uri);
            }
        } catch (Exception e) {
            setStatus(
                    context.getString(R.string.package_error, e.getMessage()), CinemaUi.Tone.ERROR);
        }
    }

    /** The film's title, or null for the manual player. */
    String title() {
        return title;
    }

    boolean hasAd() {
        return hasAd;
    }

    boolean hasSubtitles() {
        return hasSubtitles;
    }

    boolean hasFingerprint() {
        return reference != null && matcher != null;
    }

    private void loadFingerprint(Uri uri) {
        setStatus(context.getString(R.string.loading_fingerprint), CinemaUi.Tone.NEUTRAL);
        background.execute(
                () -> {
                    try (InputStream in = context.getContentResolver().openInputStream(uri)) {
                        if (in == null) throw new IOException("Cannot read fingerprint");
                        FingerprintReference read = FingerprintReference.read(in);
                        handler.post(
                                () -> {
                                    if (released) return;
                                    reference = read;
                                    matcher = new LandmarkMatcher(read);
                                    setStatus(
                                            context.getString(R.string.player_ready_film),
                                            CinemaUi.Tone.NEUTRAL);
                                    // Opening the player means watching now: start listening.
                                    if (host != null && !listening) host.onReadyToListen();
                                });
                    } catch (Exception e) {
                        handler.post(
                                () -> {
                                    if (released) return;
                                    reference = null;
                                    matcher = null;
                                    setStatus(
                                            context.getString(R.string.fingerprint_error),
                                            CinemaUi.Tone.ERROR);
                                    message(e.getMessage());
                                });
                    }
                });
    }

    private void loadSubtitles(Uri uri) {
        background.execute(
                () -> {
                    try (InputStream in = context.getContentResolver().openInputStream(uri)) {
                        if (in == null) throw new IOException("Unable to open selected subtitles");
                        SubtitleTimeline parsed =
                                SubtitleTimeline.parse(
                                        new InputStreamReader(in, StandardCharsets.UTF_8));
                        handler.post(() -> subtitleTimeline = parsed);
                    } catch (Exception e) {
                        handler.post(
                                () ->
                                        setStatus(
                                                context.getString(
                                                        R.string.sdh_error, e.getMessage()),
                                                CinemaUi.Tone.ERROR));
                    }
                });
    }

    private void loadAd(Uri uri) {
        closeAd();
        showAdStatus("Decoding metadata / preparing AD file…");
        try {
            adPlayer = new MediaPlayer();
            adPlayer.setAudioAttributes(
                    new AudioAttributes.Builder()
                            .setUsage(AudioAttributes.USAGE_MEDIA)
                            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                            .build());
            adPlayer.setDataSource(context, uri);
            adPlayer.setOnErrorListener(
                    (mp, what, extra) -> {
                        handler.post(
                                () -> {
                                    closeAd();
                                    setStatus(
                                            context.getString(R.string.ad_decode_failed),
                                            CinemaUi.Tone.ERROR);
                                    showAdStatus(
                                            "Media decoder error (what="
                                                    + what
                                                    + ", extra="
                                                    + extra
                                                    + ")");
                                });
                        return true;
                    });
            adPlayer.setOnPreparedListener(
                    mp -> {
                        adPrepared = true;
                        adPrimed = false;
                        showAdStatus("AD decoded and ready. Run the AD test before synchronizing.");
                        verifyHeadphones();
                    });
            adPlayer.setOnSeekCompleteListener(
                    mp -> {
                        if (mp != adPlayer) return;
                        adSeeking = false;
                        if (adTestActive) {
                            if (headsetOutput() == null) {
                                stopAdTest("Test blocked: no confirmed headphone media output");
                                return;
                            }
                            try {
                                beginMutedPlayback(mp, true);
                                handler.removeCallbacks(stopAdTestRunnable);
                                handler.postDelayed(stopAdTestRunnable, 10000);
                            } catch (Exception e) {
                                stopAdTest("Test start failed: " + e.getMessage());
                            }
                        } else if (listening
                                && adPrepared
                                && headsetOutput() != null
                                && isConfident()) {
                            try {
                                beginMutedPlayback(mp, false);
                                adPrimed = true;
                            } catch (Exception e) {
                                adPrimed = false;
                                showAdStatus("AD start failed: " + e.getMessage());
                            }
                        } else
                            showAdStatus("AD seek finished; awaiting confirmed lock + headphones");
                    });
            adPlayer.setOnCompletionListener(
                    mp -> {
                        if (adTestActive) stopAdTest("AD file ended during test");
                        else {
                            adPrimed = false;
                            showAdStatus("AD reached end of audio file");
                        }
                    });
            adPlayer.prepareAsync();
        } catch (Exception e) {
            closeAd();
            setStatus(context.getString(R.string.ad_error, e.getMessage()), CinemaUi.Tone.ERROR);
            showAdStatus("AD could not be opened: " + e.getMessage());
        }
    }

    private void closeAd() {
        handler.removeCallbacks(stopAdTestRunnable);
        adTestActive = false;
        adSeekingSinceMs = 0;
        appliedPlaybackRate = 1.0f;
        adPrepared = false;
        adPrimed = false;
        adSeeking = false;
        actualOutputVerified = false;
        routeVerificationStartedMs = 0;
        if (adPlayer != null) {
            try {
                adPlayer.reset();
                adPlayer.release();
            } catch (IllegalStateException e) {
                Log.w(TAG, "AD player release failed", e);
            }
            adPlayer = null;
        }
    }

    // ---- What the player shows ----

    void setStatus(String text, CinemaUi.Tone tone) {
        statusText = text;
        statusTone = tone;
    }

    String statusText() {
        return statusText;
    }

    CinemaUi.Tone statusTone() {
        return statusTone;
    }

    /** Film time with milliseconds, or dashes before the film is recognized. */
    String timeText() {
        return timeText;
    }

    /** The subtitle for the current film position, or "" when there is none. */
    String currentCue() {
        return currentCue;
    }

    /** Where the AD plays, or a request to connect headphones. */
    String routeText() {
        return routeText;
    }

    boolean routeWarning() {
        return routeWarning;
    }

    String metricsText() {
        return metricsText;
    }

    String outputDiagnosticsText() {
        return outputDiagnosticsText;
    }

    String adStatusText() {
        return adStatusText;
    }

    String adProgressText() {
        return adProgressText;
    }

    String logSnapshot() {
        return log.toString();
    }

    private void showAdStatus(String text) {
        adStatusText = "AD: " + text;
    }

    // ---- Settings for this screening ----

    boolean isAdEnabled() {
        return adEnabled;
    }

    /** Switches the audio description on or off. Synchronization and subtitles carry on. */
    void setAdEnabled(boolean enabled) {
        adEnabled = enabled;
        if (enabled) adPrimed = false; // Seek to the current film position before playing.
        else pauseAd();
    }

    int settingsAdShiftMs() {
        return settingsAdShiftMs;
    }

    int settingsSubtitleShiftMs() {
        return settingsSubtitleShiftMs;
    }

    int sessionAdShiftMs() {
        return sessionAdShiftMs;
    }

    int sessionSubtitleShiftMs() {
        return sessionSubtitleShiftMs;
    }

    void setSessionAdShiftMs(int ms) {
        sessionAdShiftMs = ms;
        // Small shifts are below the automatic correction's limits, so the AD seeks to its new
        // position once.
        adPrimed = false;
    }

    void setSessionSubtitleShiftMs(int ms) {
        sessionSubtitleShiftMs = ms;
    }

    private double adOffsetSeconds() {
        return (settingsAdShiftMs + sessionAdShiftMs) / 1000.0;
    }

    private double subtitleOffsetSeconds() {
        return (settingsSubtitleShiftMs + sessionSubtitleShiftMs) / 1000.0;
    }

    /** The subtitle at a film position, for the diagnostics preview. Null without subtitles. */
    String cueAt(double filmSeconds) {
        SubtitleTimeline timeline = subtitleTimeline;
        if (timeline == null) return null;
        return timeline.textAt(Math.round((filmSeconds + subtitleOffsetSeconds()) * 1000.0));
    }

    // ---- Listening ----

    boolean isListening() {
        return listening;
    }

    /**
     * Starts the microphone and the film clock. The caller must be a visible Activity with the
     * microphone permission granted, because Android restricts microphone foreground services
     * started from the background.
     */
    void startListening() {
        if (listening || released || !hasFingerprint()) return;
        if (adTestActive) stopAdTest("Manual test stopped: listening started");
        try {
            hooks.enterForeground();
        } catch (RuntimeException e) {
            message(context.getString(R.string.session_start_failed, e.getMessage()));
            return;
        }
        synchronized (clockGuard) {
            clock = new SyncClock(reference.durationSeconds);
        }
        ring = new AudioRing(AUDIO_SR, 12);
        adPrimed = false;
        observedLockGeneration = 0;
        analysisBusy.set(false);
        listening = true;
        int session = ++sessionGeneration;
        lastClockStatus = "";
        sessionStartNanos = SystemClock.elapsedRealtimeNanos();
        lastSyncState = SyncClock.State.SEARCHING;
        setStatus(context.getString(R.string.status_listening), CinemaUi.Tone.ACTIVE);
        latestDetails = "Waiting for first eight-second sample";
        AudioRing recordingRing = ring;
        captureThread = new Thread(() -> captureLoop(session, recordingRing), "cs-mic-capture");
        captureThread.start();
        handler.postDelayed(analyzeTick, 1000);
    }

    void stopListening() {
        boolean wasListening = listening;
        listening = false;
        sessionGeneration++;
        handler.removeCallbacks(analyzeTick);
        if (adPlayer != null) pauseAd();
        lastSyncState = null;
        timeText = formatTime(Double.NaN);
        currentCue = "";
        if (wasListening) {
            setStatus(context.getString(R.string.status_stopped), CinemaUi.Tone.NEUTRAL);
            hooks.leaveForeground();
        }
    }

    /** Ends the session for good: microphone, AD player, and background work. */
    void release() {
        if (released) return;
        stopListening();
        if (adTestActive) stopAdTest("Session ended");
        released = true;
        host = null;
        audio().unregisterAudioDeviceCallback(devicesCallback);
        handler.removeCallbacks(ticker);
        handler.removeCallbacks(analyzeTick);
        closeAd();
        background.shutdownNow();
    }

    private boolean isConfident() {
        synchronized (clockGuard) {
            return clock != null && clock.hasLock();
        }
    }

    private void captureLoop(int session, AudioRing recordingRing) {
        AudioRecord capture = null;
        try {
            int min =
                    AudioRecord.getMinBufferSize(
                            AUDIO_SR, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT);
            if (min <= 0) throw new IOException(context.getString(R.string.mic_unsupported));
            int bytes = Math.max(min * 3, 8192);
            capture =
                    new AudioRecord(
                            MediaRecorder.AudioSource.MIC,
                            AUDIO_SR,
                            AudioFormat.CHANNEL_IN_MONO,
                            AudioFormat.ENCODING_PCM_16BIT,
                            bytes);
            if (capture.getState() != AudioRecord.STATE_INITIALIZED)
                throw new IOException(context.getString(R.string.mic_init_failed));
            for (AudioDeviceInfo device : audio().getDevices(AudioManager.GET_DEVICES_INPUTS)) {
                if (device.getType() == AudioDeviceInfo.TYPE_BUILTIN_MIC) {
                    capture.setPreferredDevice(device);
                    break;
                }
            }
            capture.startRecording();
            short[] temp = new short[2048];
            while (listening && session == sessionGeneration) {
                int n = capture.read(temp, 0, temp.length, AudioRecord.READ_BLOCKING);
                if (n > 0) recordingRing.put(temp, n, SystemClock.elapsedRealtimeNanos());
                else if (n < 0)
                    throw new IOException(context.getString(R.string.mic_read_error, n));
            }
        } catch (Exception e) {
            String text = e.getMessage();
            handler.post(
                    () -> {
                        if (session != sessionGeneration) return;
                        stopListening();
                        setStatus(
                                context.getString(R.string.microphone_error), CinemaUi.Tone.ERROR);
                        message(
                                text == null
                                        ? context.getString(R.string.microphone_failed)
                                        : text);
                    });
        } finally {
            if (capture != null) {
                try {
                    if (capture.getRecordingState() == AudioRecord.RECORDSTATE_RECORDING)
                        capture.stop();
                } catch (IllegalStateException e) {
                    Log.w(TAG, "Microphone stop failed", e);
                }
                capture.release();
            }
        }
    }

    private final Runnable analyzeTick =
            new Runnable() {
                @Override
                public void run() {
                    if (!listening) return;
                    if (analysisBusy.compareAndSet(false, true)) {
                        AudioRing.Snapshot s = ring.recent(INPUT_SAMPLES);
                        if (s == null) analysisBusy.set(false);
                        else analyze(s, sessionGeneration);
                    }
                    handler.postDelayed(this, 2000);
                }
            };

    private void analyze(AudioRing.Snapshot s, int session) {
        LandmarkMatcher m = matcher;
        background.execute(
                () -> {
                    try {
                        LandmarkMatcher.Result r =
                                m.match(
                                        LandmarkExtractor.extract(
                                                LandmarkExtractor.downsample44100(s.data)));
                        double when = s.endElapsedNanos / 1e9;
                        synchronized (clockGuard) {
                            if (listening
                                    && session == sessionGeneration
                                    && clock != null
                                    && r.matched)
                                clock.observe(r.queryStartSeconds + WINDOW_SECONDS, when);
                        }
                        handler.post(
                                () -> {
                                    if (!listening || session != sessionGeneration) return;
                                    latestDetails =
                                            String.format(
                                                    Locale.US,
                                                    "Candidate: %s · votes %d · margin %.2f ·"
                                                            + " landmarks %d",
                                                    r.matched ? "yes" : "no",
                                                    r.bestVotes,
                                                    r.ratio,
                                                    r.queryCount);
                                    appendObservation(r);
                                });
                    } catch (Exception e) {
                        handler.post(
                                () -> {
                                    if (session == sessionGeneration)
                                        latestDetails = "Analysis error: " + e.getMessage();
                                });
                    } finally {
                        analysisBusy.set(false);
                    }
                });
    }

    private void appendObservation(LandmarkMatcher.Result r) {
        if (log.length() > 1_000_000) return;
        double now = SystemClock.elapsedRealtimeNanos() / 1e9;
        SyncClock.State state;
        double position;
        synchronized (clockGuard) {
            if (clock == null) return;
            state = clock.state(now);
            position = clock.estimate(now);
        }
        int adMs = (adPrepared && adPlayer != null) ? adPlayer.getCurrentPosition() : -1;
        log.append(
                String.format(
                        Locale.US,
                        "%.3f,%s,%.3f,%d,%.3f,%d,%s\n",
                        now - sessionStartNanos / 1e9,
                        state,
                        position,
                        r.bestVotes,
                        r.ratio,
                        adMs,
                        r.reason));
    }

    private void vibrateOnLock() {
        if (!CinemaPreferences.get(context).getBoolean(CinemaPreferences.VIBRATE_ON_LOCK, true))
            return;
        Vibrator vibrator = (Vibrator) context.getSystemService(Context.VIBRATOR_SERVICE);
        if (vibrator == null || !vibrator.hasVibrator()) return;
        try {
            if (Build.VERSION.SDK_INT >= 29)
                vibrator.vibrate(
                        VibrationEffect.createPredefined(VibrationEffect.EFFECT_HEAVY_CLICK));
            else
                vibrator.vibrate(
                        VibrationEffect.createOneShot(60, VibrationEffect.DEFAULT_AMPLITUDE));
        } catch (RuntimeException e) {
            Log.w(TAG, "Lock vibration unavailable", e);
        }
    }

    // ---- Audio description ----

    boolean isAdTestActive() {
        return adTestActive;
    }

    /** Plays ten seconds of AD from a position, without synchronization, to test the output. */
    void startAdTest(String positionSeconds) {
        if (!adPrepared || adPlayer == null) {
            showAdStatus(
                    "No decoded AD file. Choose an M4A or WAV file and wait until it is ready.");
            return;
        }
        if (headsetOutput() == null) {
            showAdStatus("Test blocked: connect headphones");
            return;
        }
        if (listening) stopListening();
        int atMs;
        try {
            atMs =
                    (int)
                            Math.round(
                                    Double.parseDouble(positionSeconds.trim().replace(',', '.'))
                                            * 1000.0);
        } catch (Exception e) {
            showAdStatus("Enter a numeric AD test position in seconds");
            return;
        }
        if (atMs < 0 || atMs >= adPlayer.getDuration()) {
            showAdStatus(
                    "Test time outside AD duration: "
                            + formatTime(adPlayer.getDuration() / 1000.0));
            return;
        }
        pauseAd();
        adTestActive = true;
        adSeeking = true;
        adSeekingSinceMs = SystemClock.elapsedRealtime();
        showAdStatus("Seeking AD for manual test at " + formatTime(atMs / 1000.0));
        try {
            adPlayer.seekTo(atMs, MediaPlayer.SEEK_CLOSEST);
        } catch (Exception e) {
            stopAdTest("Manual test seek failed: " + e.getMessage());
        }
    }

    void stopAdTest(String explanation) {
        handler.removeCallbacks(stopAdTestRunnable);
        if (adTestActive && adPlayer != null && adPrepared) {
            try {
                if (adPlayer.isPlaying()) adPlayer.pause();
            } catch (IllegalStateException e) {
                Log.w(TAG, "AD test pause failed", e);
            }
        }
        adTestActive = false;
        adSeeking = false;
        adSeekingSinceMs = 0;
        adPrimed = false;
        actualOutputVerified = false;
        routeVerificationStartedMs = 0;
        showAdStatus(explanation);
    }

    private void beginMutedPlayback(MediaPlayer mp, boolean test) {
        // The operating system's Media Output selector chooses the actual media output.
        // Explicitly forcing a Bluetooth SCO device is not reliable and can yield silence.
        mp.setPreferredDevice(null);
        mp.setVolume(0f, 0f);
        actualOutputVerified = false;
        routeVerificationStartedMs = SystemClock.elapsedRealtime();
        mp.start();
        showAdStatus(
                test
                        ? "AD test started muted. Checking the actual output…"
                        : "AD started muted. Verifying the headphone route…");
    }

    private void pauseAd() {
        if (adPlayer != null && adPrepared) {
            try {
                if (adPlayer.isPlaying()) adPlayer.pause();
            } catch (IllegalStateException e) {
                Log.w(TAG, "AD pause failed", e);
            }
        }
        adPrimed = false;
        adLargeDivergenceSinceMs = 0;
        actualOutputVerified = false;
        routeVerificationStartedMs = 0;
        if (adPlayer != null && adPrepared) {
            try {
                adPlayer.setVolume(0f, 0f);
            } catch (IllegalStateException e) {
                Log.w(TAG, "AD mute failed", e);
            }
        }
        // Preserve the last applied rate; a subsequent seek/start must restore 1x if required.
    }

    /**
     * Keep AD on the same gently-corrected clock as SDH, without inferring physical speaker latency
     * from MediaPlayer.getCurrentPosition().
     */
    private void applyClockPlaybackRate(double requestedRate) {
        if (adPlayer == null
                || !adPrepared
                || !adPrimed
                || adSeeking
                || adTestActive
                || !actualOutputVerified) return;
        final float rate =
                (float)
                        Math.max(
                                1.0 - SyncClock.MAX_SLEW_FRACTION,
                                Math.min(1.0 + SyncClock.MAX_SLEW_FRACTION, requestedRate));
        if (Math.abs(rate - appliedPlaybackRate) < 0.0001f) return;
        try {
            if (adPlayer.isPlaying()) {
                adPlayer.setPlaybackParams(new PlaybackParams().setSpeed(rate).setPitch(1.0f));
                appliedPlaybackRate = rate;
            }
        } catch (IllegalStateException | IllegalArgumentException e) {
            showAdStatus("AD playback-rate control unavailable: " + e.getMessage());
        }
    }

    private void updateAd(SyncClock.State state, double filmNow) {
        if (!adPrepared || adPlayer == null || adTestActive) return;
        if (!adEnabled) {
            pauseAd();
            return;
        }
        if (headsetOutput() == null) {
            pauseAd();
            showAdStatus("Playback blocked: no approved headphones detected");
            return;
        }
        if (!PlaybackTimelinePolicy.hasVerifiedOrigin(state) || !Double.isFinite(filmNow)) {
            pauseAd();
            showAdStatus("Waiting for first confirmed film position");
            return;
        }
        // During unverified jumps and long holdover, never chase a speculative match.
        // An already playing AD track continues on its media clock without disruption.
        if (state == SyncClock.State.SEEK_CANDIDATE) return;
        if (PlaybackTimelinePolicy.deferCorrection(state) && adPrimed) return;
        if (adSeeking) {
            if (SystemClock.elapsedRealtime() - adSeekingSinceMs > 5000) {
                adSeeking = false;
                pauseAd();
                showAdStatus("AD seek took over 5 seconds; retrying");
            }
            return;
        }
        // Existing AD must correspond to same film timeline. Positive offset means later in AD
        // file.
        int target = (int) Math.round((filmNow + adOffsetSeconds()) * 1000);
        int end = adPlayer.getDuration();
        if (target < 0 || target >= end) {
            pauseAd();
            showAdStatus(
                    "Matched film time is outside AD recording duration ("
                            + formatTime(end / 1000.0)
                            + ")");
            return;
        }
        int current = adPlayer.getCurrentPosition();
        // A normal phase slew must NEVER invoke a sudden AD seek. Recover from a
        // sustained playback-system failure only after a much larger discrepancy.
        long nowMs = SystemClock.elapsedRealtime();
        if (adPrimed && Math.abs(current - target) > 5000) {
            if (adLargeDivergenceSinceMs == 0) adLargeDivergenceSinceMs = nowMs;
        } else adLargeDivergenceSinceMs = 0;
        boolean sustainedDecoderFailure =
                adLargeDivergenceSinceMs > 0 && nowMs - adLargeDivergenceSinceMs >= 3000;
        if (!adPrimed || sustainedDecoderFailure) {
            pauseAd();
            adSeeking = true;
            adSeekingSinceMs = SystemClock.elapsedRealtime();
            showAdStatus("AD seeking to film time " + formatTime(target / 1000.0));
            try {
                adPlayer.seekTo(target, MediaPlayer.SEEK_CLOSEST);
            } catch (Exception e) {
                adSeeking = false;
                showAdStatus("AD seek failed: " + e.getMessage());
            }
        }
    }

    // ---- Audio outputs ----

    /** The personal output Android most likely plays media through, or null if there is none. */
    private AudioDeviceInfo headsetOutput() {
        AudioDeviceInfo best = null;
        int bestRank = HeadphoneOutputs.NOT_PERSONAL;
        for (AudioDeviceInfo device : audio().getDevices(AudioManager.GET_DEVICES_OUTPUTS)) {
            int rank = HeadphoneOutputs.rank(device.getType());
            if (rank < bestRank) {
                best = device;
                bestRank = rank;
            }
        }
        return best;
    }

    private void verifyHeadphones() {
        if (released) return;
        AudioDeviceInfo route = headsetOutput();
        showRoute(route);
        if (route == null) {
            if (adTestActive) stopAdTest("AD test stopped: no approved headphones");
            else if (adPrepared) showAdStatus("Playback blocked: no approved headphone route");
            pauseAd();
        }
    }

    private void showRoute(AudioDeviceInfo device) {
        routeWarning = device == null;
        routeText =
                device == null
                        ? context.getString(R.string.ad_connect_headphones)
                        : context.getString(R.string.ad_plays_through, friendlyName(device));
    }

    /** "Sony WH-1000XM4" for Bluetooth and similar devices, "Wired headphones" for wired ones. */
    private String friendlyName(AudioDeviceInfo device) {
        CharSequence product = device.getProductName();
        if (HeadphoneOutputs.hasUsefulName(device.getType())
                && product != null
                && !product.toString().trim().isEmpty()
                && !product.toString().equals(Build.MODEL)) return product.toString().trim();
        return deviceLabel(device);
    }

    /** User-facing name of an output, for example "Wired headphones". */
    private String deviceLabel(AudioDeviceInfo device) {
        if (device == null) return context.getString(R.string.device_none);
        switch (device.getType()) {
            case AudioDeviceInfo.TYPE_BLUETOOTH_A2DP:
                return context.getString(R.string.device_bt_media);
            case AudioDeviceInfo.TYPE_BLUETOOTH_SCO:
                return context.getString(R.string.device_bt_call);
            case AudioDeviceInfo.TYPE_BLE_HEADSET:
                return context.getString(R.string.device_ble);
            case AudioDeviceInfo.TYPE_HEARING_AID:
                return context.getString(R.string.device_hearing_aid);
            case AudioDeviceInfo.TYPE_WIRED_HEADPHONES:
                return context.getString(R.string.device_wired_headphones);
            case AudioDeviceInfo.TYPE_WIRED_HEADSET:
                return context.getString(R.string.device_wired_headset);
            case AudioDeviceInfo.TYPE_USB_HEADSET:
                return context.getString(R.string.device_usb_headset);
            case AudioDeviceInfo.TYPE_USB_DEVICE:
                return context.getString(R.string.device_usb_device);
            case AudioDeviceInfo.TYPE_USB_ACCESSORY:
                return context.getString(R.string.device_usb_accessory);
            case AudioDeviceInfo.TYPE_BUILTIN_SPEAKER:
                return context.getString(R.string.device_speaker);
            case AudioDeviceInfo.TYPE_BUILTIN_EARPIECE:
                return context.getString(R.string.device_earpiece);
            default:
                return context.getString(R.string.device_other, device.getType());
        }
    }

    /** Diagnostic name of an output, with Android's device ID. */
    private static String deviceName(AudioDeviceInfo device) {
        if (device == null) return "none";
        String label;
        switch (device.getType()) {
            case AudioDeviceInfo.TYPE_BLUETOOTH_A2DP:
                label = "Bluetooth media (A2DP)";
                break;
            case AudioDeviceInfo.TYPE_BLUETOOTH_SCO:
                label = "Bluetooth call audio (SCO)";
                break;
            case AudioDeviceInfo.TYPE_BLE_HEADSET:
                label = "Bluetooth LE headset";
                break;
            case AudioDeviceInfo.TYPE_HEARING_AID:
                label = "hearing aid";
                break;
            case AudioDeviceInfo.TYPE_WIRED_HEADPHONES:
                label = "wired headphones";
                break;
            case AudioDeviceInfo.TYPE_WIRED_HEADSET:
                label = "wired headset";
                break;
            case AudioDeviceInfo.TYPE_USB_HEADSET:
                label = "USB headset";
                break;
            case AudioDeviceInfo.TYPE_USB_DEVICE:
                label = "USB audio device";
                break;
            case AudioDeviceInfo.TYPE_USB_ACCESSORY:
                label = "USB accessory";
                break;
            case AudioDeviceInfo.TYPE_BUILTIN_SPEAKER:
                label = "Phone speaker";
                break;
            case AudioDeviceInfo.TYPE_BUILTIN_EARPIECE:
                label = "Phone earpiece";
                break;
            default:
                label = "device type " + device.getType();
                break;
        }
        return label + " (#" + device.getId() + ")";
    }

    private void inspectPlaybackRoute() {
        if (adPlayer == null || !adPrepared) {
            outputDiagnosticsText = "Actual output: not playing";
            return;
        }
        AudioManager manager = audio();
        int level = manager.getStreamVolume(AudioManager.STREAM_MUSIC);
        int max = manager.getStreamMaxVolume(AudioManager.STREAM_MUSIC);
        AudioDeviceInfo expected = headsetOutput();
        AudioDeviceInfo actual = null;
        boolean playing;
        try {
            playing = adPlayer.isPlaying();
            if (playing && Build.VERSION.SDK_INT >= 28) actual = adPlayer.getRoutedDevice();
        } catch (Exception e) {
            return;
        }
        outputDiagnosticsText =
                "Media volume "
                        + level
                        + "/"
                        + max
                        + " · audio mode "
                        + manager.getMode()
                        + "\nApproved: "
                        + deviceName(expected)
                        + "\nActual output: "
                        + (playing ? deviceName(actual) : "not playing");
        if (!playing) return;
        if (expected == null) {
            if (adTestActive) stopAdTest("Output stopped: no approved headphones");
            else {
                pauseAd();
                showAdStatus("AD paused: no approved headphones");
            }
            return;
        }
        if (Build.VERSION.SDK_INT < 28) {
            if (adTestActive) stopAdTest("Cannot verify actual route on Android below 9");
            else {
                pauseAd();
                showAdStatus("Output requires Android 9+ for route verification");
            }
            return;
        }
        if (actual == null) {
            // A playback timestamp does not establish that an output device is working.
            if (!actualOutputVerified
                    && SystemClock.elapsedRealtime() - routeVerificationStartedMs
                            > ROUTE_TIMEOUT_MS) {
                if (adTestActive)
                    stopAdTest("No actual output device after 2.4s; Android route unresolved");
                else {
                    pauseAd();
                    showAdStatus("AD muted: Android reports no output route");
                }
            } else showAdStatus("AD muted until Android confirms the headphone output");
            return;
        }
        if (!HeadphoneOutputs.isPersonal(actual.getType())) {
            String reason = "Actual media route " + deviceName(actual) + " is not headphones";
            if (adTestActive) stopAdTest("Output stopped: " + reason);
            else {
                pauseAd();
                showAdStatus("AD muted: " + reason);
            }
            return;
        }
        if (!actualOutputVerified) {
            adPlayer.setVolume(1f, 1f);
            actualOutputVerified = true;
        }
        showRoute(actual);
        if (level == 0)
            showAdStatus("Headphones verified, but media volume is zero. Raise the media volume.");
        else if (adTestActive)
            showAdStatus("AD test playing · verified output: " + deviceName(actual));
        else if (listening && adPrimed)
            showAdStatus("Playing · verified output: " + deviceName(actual));
    }

    // ---- The session's own clock tick, independent of the player screen ----

    private final Runnable ticker =
            new Runnable() {
                @Override
                public void run() {
                    if (released) return;
                    if (listening && clock != null) tickClock();
                    inspectPlaybackRoute();
                    adProgressText = describeAdProgress();
                    handler.postDelayed(this, 250);
                }
            };

    private void tickClock() {
        double now = SystemClock.elapsedRealtimeNanos() / 1e9;
        SyncClock.State state;
        double film;
        int lockGeneration;
        double confirmedAge;
        double clockRate, remainingSlew;
        SyncClock.Correction correction;
        synchronized (clockGuard) {
            state = clock.state(now);
            film = clock.estimate(now);
            lockGeneration = clock.lockGeneration();
            confirmedAge = clock.confirmedAge(now);
            clockRate = clock.playbackRate(now);
            remainingSlew = clock.slewRemaining(now);
            correction = clock.lastAction();
        }
        // A confirmed jump must reposition AD and SDH together. Only the new acoustic
        // confirmation is allowed to change the shared film anchor.
        if (lockGeneration > 0
                && observedLockGeneration > 0
                && lockGeneration != observedLockGeneration) adPrimed = false;
        observedLockGeneration = lockGeneration;
        boolean known = state != SyncClock.State.SEARCHING && state != SyncClock.State.VERIFYING;
        timeText = formatTime(known ? film : Double.NaN);
        CinemaUi.Tone tone;
        int status;
        switch (state) {
            case LOCKED:
                tone = CinemaUi.Tone.OK;
                status = R.string.status_synchronized;
                break;
            case HOLDOVER:
                tone = CinemaUi.Tone.WARNING;
                status = R.string.status_holdover;
                break;
            case SEEK_CANDIDATE:
                tone = CinemaUi.Tone.WARNING;
                status = R.string.status_checking_jump;
                break;
            case VERIFYING:
                tone = CinemaUi.Tone.ACTIVE;
                status = R.string.status_verifying;
                break;
            default:
                tone = CinemaUi.Tone.ACTIVE;
                status = R.string.status_listening;
                break;
        }
        String description = context.getString(status);
        if (!description.equals(lastClockStatus)) {
            setStatus(description, tone);
            lastClockStatus = description;
        }
        // Confirm a new lock with a short vibration, but not the return from a checked jump.
        if (state == SyncClock.State.LOCKED
                && lastSyncState != null
                && lastSyncState != SyncClock.State.LOCKED
                && lastSyncState != SyncClock.State.SEEK_CANDIDATE) vibrateOnLock();
        lastSyncState = state;
        String diagnostic = latestDetails;
        if (Double.isFinite(confirmedAge) && state != SyncClock.State.LOCKED)
            diagnostic +=
                    String.format(
                            Locale.US,
                            "\nLast verified soundtrack match: %.0f seconds ago",
                            confirmedAge);
        if (adPlayer != null && adPrepared && Double.isFinite(film)) {
            double diff = adPlayer.getCurrentPosition() / 1000.0 - (film + adOffsetSeconds());
            diagnostic +=
                    String.format(Locale.US, "\nAD − estimated film: %+.2f s (uncalibrated)", diff);
        }
        diagnostic +=
                String.format(
                        Locale.US,
                        "\nClock correction: %s · remaining %+.3f s · rate %.4fx",
                        correction,
                        remainingSlew,
                        clockRate);
        metricsText = diagnostic;
        updateAd(state, film);
        applyClockPlaybackRate(clockRate);
        currentCue = cueFor(state, film);
    }

    private String cueFor(SyncClock.State state, double film) {
        // Before first lock, there is no trustworthy film timeline.
        if (!PlaybackTimelinePolicy.hasVerifiedOrigin(state) || !Double.isFinite(film)) return "";
        String cue = cueAt(film);
        return cue == null ? "" : cue;
    }

    private String describeAdProgress() {
        if (adPlayer == null || !adPrepared) return "AD playback position: --";
        try {
            return "AD position "
                    + formatTime(adPlayer.getCurrentPosition() / 1000.0)
                    + " / "
                    + formatTime(adPlayer.getDuration() / 1000.0)
                    + (adPlayer.isPlaying() ? " · playing" : " · paused");
        } catch (Exception e) {
            return "AD playback position unavailable";
        }
    }

    /** Film time with milliseconds, or dashes before the film is recognized. */
    static String formatTime(double seconds) {
        if (!Double.isFinite(seconds) || seconds < 0) return "--:--:--.---";
        long ms = Math.round(seconds * 1000);
        return String.format(
                Locale.US,
                "%02d:%02d:%02d.%03d",
                ms / 3600000,
                (ms / 60000) % 60,
                (ms / 1000) % 60,
                ms % 1000);
    }
}
