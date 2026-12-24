// SPDX-License-Identifier: Apache-2.0
package org.cinemaaccesslab.inkino;

import android.Manifest;
import android.app.Activity;
import android.content.BroadcastReceiver;
import android.content.ComponentName;
import android.content.Context;
import android.content.Intent;
import android.content.IntentFilter;
import android.content.ServiceConnection;
import android.content.pm.ActivityInfo;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Typeface;
import android.media.AudioManager;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.IBinder;
import android.os.Looper;
import android.util.TypedValue;
import android.view.GestureDetector;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.WindowManager;
import android.view.accessibility.AccessibilityNodeInfo;
import android.widget.Button;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;

import org.cinemaaccesslab.inkino.ui.CinemaUi;
import org.cinemaaccesslab.inkino.ui.ShiftControl;
import org.cinemaaccesslab.inkino.ui.SubtitleControlBar;

import java.io.IOException;
import java.io.OutputStream;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;

/**
 * The player screen. It shows a {@link PlaybackSession} that runs in {@link
 * SessionForegroundService}: status, film position, audio description, and subtitles. If Android
 * destroys this screen, the session keeps running, and the screen finds it again when it is
 * reopened. Closing the screen ends the session. Experimental: not safe for audience-facing
 * accessibility delivery.
 */
public final class MainActivity extends Activity {
    // What the player is opened with: files of a downloaded package (app-private paths from the
    // catalogue), or document URIs chosen on the manual setup page. Fingerprint is required.
    static final String EXTRA_TITLE = "package_title";
    static final String EXTRA_FINGERPRINT_PATH = "package_fingerprint";
    static final String EXTRA_AD_PATH = "package_ad";
    static final String EXTRA_SDH_PATH = "package_sdh";
    static final String EXTRA_FINGERPRINT_URI = "manual_fingerprint";
    static final String EXTRA_AD_URI = "manual_ad";
    static final String EXTRA_SDH_URI = "manual_sdh";

    private static final int EXPORT_LOG = 1, MIC_PERMISSION = 2;
    private static final int WHITE = CinemaUi.TEXT,
            BLACK = CinemaUi.BACKGROUND,
            SUBTEXT = CinemaUi.MUTED;
    private static final int ACCENT = CinemaUi.ACCENT;

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final ExecutorService background = Executors.newSingleThreadExecutor();
    private SessionForegroundService service;
    private PlaybackSession session;
    private boolean bound;
    private boolean foreground = true;
    // Listening was asked for while this screen was paused; onResume starts it.
    private boolean startWhenVisible = false;

    private TextView subtitleView, fullscreenSubtitleView;
    private TextView headingView;
    private ScrollView manualScroll;
    private FrameLayout fullscreenSubtitleLayer;
    private boolean subtitleFullscreen = false;
    private int previousOrientationRequest = ActivityInfo.SCREEN_ORIENTATION_UNSPECIFIED;
    private int previousDisplayOrientation = Configuration.ORIENTATION_PORTRAIT;
    private int previousUiVisibility = 0;
    private LinearLayout subtitleSection, subtitleShiftSlot, adShiftSlot;
    private ShiftControl subtitleShift, adShift;
    private SubtitleControlBar subtitleControls;
    private TextView timingHelpView;
    private int subtitleSizeSp = 32;
    private String lastCueDisplayed = null;
    private boolean wasListening = false;
    private LinearLayout diagnosticsPanel;
    private Button diagnosticsToggle;
    private TextView statusView,
            timeView,
            metricsView,
            routingView,
            adStatusView,
            adProgressView,
            outputDiagnosticsView;
    private EditText testPositionInput;
    private Button testAdButton;
    private Button adToggle;
    private String shownStatus = "";

    private final BroadcastReceiver stopReceiver =
            new BroadcastReceiver() {
                @Override
                public void onReceive(Context context, Intent intent) {
                    // Stop in the notification closes the player; opening the film starts again.
                    if (SessionForegroundService.ACTION_STOP_UI.equals(intent.getAction()))
                        finish();
                }
            };

    private final PlaybackSession.Host host =
            new PlaybackSession.Host() {
                @Override
                public void onReadyToListen() {
                    // Opening the player means watching now: start listening.
                    if (foreground) startListeningWithPermission();
                    else startWhenVisible = true;
                }

                @Override
                public void onMessage(String message) {
                    toast(message);
                }
            };

    private final ServiceConnection connection =
            new ServiceConnection() {
                @Override
                public void onServiceConnected(ComponentName name, IBinder binder) {
                    service = ((SessionForegroundService.LocalBinder) binder).service();
                    connectSession();
                }

                @Override
                public void onServiceDisconnected(ComponentName name) {
                    session = null;
                    service = null;
                }
            };

    @Override
    public void onCreate(Bundle state) {
        super.onCreate(state);
        // Allow the display to sleep: an active session uses a user-visible FGS + partial wake
        // lock.
        setVolumeControlStream(AudioManager.STREAM_MUSIC);
        subtitleSizeSp =
                CinemaPreferences.get(this)
                        .getInt(
                                CinemaPreferences.SUBTITLE_SIZE,
                                CinemaPreferences.SUBTITLE_SIZE_DEFAULT);
        buildUi();
        IntentFilter stopFilter = new IntentFilter(SessionForegroundService.ACTION_STOP_UI);
        if (Build.VERSION.SDK_INT >= 33)
            registerReceiver(stopReceiver, stopFilter, Context.RECEIVER_NOT_EXPORTED);
        else registerReceiver(stopReceiver, stopFilter);
        bound =
                bindService(
                        new Intent(this, SessionForegroundService.class),
                        connection,
                        BIND_AUTO_CREATE);
        handler.post(ticker);
    }

    /**
     * Finds the session for this screen: the running one when Android recreated the screen or the
     * notification opened it, or a new one for the film in the intent.
     */
    private void connectSession() {
        String key = PlaybackSession.keyFor(getIntent());
        if (key != null) {
            session = service.openSession(key);
            if (!session.isLoaded()) session.load(getIntent());
        } else session = service.session();
        if (session == null) {
            setStatus(getString(R.string.player_no_film), CinemaUi.Tone.WARNING);
            return;
        }
        session.attach(host);
        String title = session.title();
        if (title != null && !title.isEmpty()) headingView.setText(title);
        showTrackSections(session.hasAd(), session.hasSubtitles());
        showAdEnabled(session.isAdEnabled());
        adShift =
                new ShiftControl(
                        this,
                        getString(R.string.audio_description),
                        session.settingsAdShiftMs(),
                        session.sessionAdShiftMs(),
                        total -> session.setSessionAdShiftMs(total - session.settingsAdShiftMs()));
        adShiftSlot.addView(adShift.view());
        subtitleShift =
                new ShiftControl(
                        this,
                        getString(R.string.subtitles),
                        session.settingsSubtitleShiftMs(),
                        session.sessionSubtitleShiftMs(),
                        total -> {
                            session.setSessionSubtitleShiftMs(
                                    total - session.settingsSubtitleShiftMs());
                            lastCueDisplayed = null;
                            subtitleControls.setValues(total, subtitleSizeSp);
                        });
        subtitleShiftSlot.addView(subtitleShift.view());
        subtitleControls.setValues(subtitleShift.totalMs(), subtitleSizeSp);
        render();
    }

    private int dp(int value) {
        return CinemaUi.dp(this, value);
    }

    private void setStatus(String message, CinemaUi.Tone tone) {
        shownStatus = message;
        CinemaUi.setStatus(statusView, message, tone);
    }

    private TextView text(String s, int sp, int color, boolean bold) {
        return CinemaUi.text(this, s, sp, color, bold);
    }

    private Button button(String title, boolean primary) {
        Button b = CinemaUi.button(this, title, primary);
        LinearLayout.LayoutParams params =
                new LinearLayout.LayoutParams(-1, dp(primary ? 72 : CinemaUi.BUTTON_HEIGHT));
        params.setMargins(0, dp(6), 0, dp(6));
        b.setLayoutParams(params);
        return b;
    }

    private void buildUi() {
        ScrollView scroll = new ScrollView(this);
        manualScroll = scroll;
        scroll.setFillViewport(true);
        scroll.setBackgroundColor(BLACK);
        LinearLayout root = CinemaUi.column(this);
        scroll.addView(root);
        LinearLayout header = CinemaUi.screenHeader(this, getString(R.string.home_manual_player));
        headingView = (TextView) header.getChildAt(1);
        root.addView(header);

        // Only what matters during the film. Synchronization starts as soon as the fingerprint is
        // loaded and stops when the page closes. Files are chosen before this screen (catalogue or
        // manual setup), and sections for tracks the film doesn't have stay hidden.
        statusView = CinemaUi.statusPill(this);
        setStatus(getString(R.string.player_preparing), CinemaUi.Tone.NEUTRAL);
        LinearLayout.LayoutParams statusParams = new LinearLayout.LayoutParams(-2, -2);
        statusParams.gravity = Gravity.CENTER_HORIZONTAL;
        statusParams.topMargin = dp(8);
        root.addView(statusView, statusParams);
        timeView = text(PlaybackSession.formatTime(Double.NaN), 40, WHITE, true);
        timeView.setTypeface(Typeface.MONOSPACE);
        timeView.setGravity(Gravity.CENTER_HORIZONTAL);
        timeView.setPadding(0, dp(12), 0, dp(12));
        root.addView(timeView);

        // Audio description: an on/off switch, where it plays, and its timing.
        adToggle = button(getString(R.string.ad_toggle_on), true);
        adToggle.setContentDescription(getString(R.string.audio_description));
        adToggle.setAccessibilityDelegate(
                new View.AccessibilityDelegate() {
                    @Override
                    public void onInitializeAccessibilityNodeInfo(
                            View host, AccessibilityNodeInfo info) {
                        super.onInitializeAccessibilityNodeInfo(host, info);
                        // TalkBack reads it as a switch: "Audio description, on".
                        info.setClassName(Switch.class.getName());
                        info.setCheckable(true);
                        info.setChecked(session == null || session.isAdEnabled());
                    }
                });
        adToggle.setOnClickListener(
                v -> {
                    if (session == null) return;
                    session.setAdEnabled(!session.isAdEnabled());
                    showAdEnabled(session.isAdEnabled());
                });
        adToggle.setVisibility(View.GONE);
        root.addView(adToggle);
        routingView = text("", 18, WHITE, false);
        routingView.setGravity(Gravity.CENTER_HORIZONTAL);
        routingView.setPadding(0, 0, 0, dp(8));
        routingView.setVisibility(View.GONE);
        root.addView(routingView);
        // The timing controls are added once the session is known, with its shifts.
        adShiftSlot = new LinearLayout(this);
        adShiftSlot.setOrientation(LinearLayout.VERTICAL);
        adShiftSlot.setVisibility(View.GONE);
        root.addView(adShiftSlot, CinemaUi.listItem(this));

        // Subtitles: the box, a way into fullscreen, and their timing.
        subtitleSection = new LinearLayout(this);
        subtitleSection.setOrientation(LinearLayout.VERTICAL);
        subtitleSection.setVisibility(View.GONE);
        subtitleSection.addView(CinemaUi.sectionHeading(this, getString(R.string.subtitles)));
        // The box on this page keeps the standard size; the chosen size is for fullscreen.
        subtitleView = text("", CinemaPreferences.SUBTITLE_SIZE_DEFAULT, WHITE, true);
        subtitleView.setGravity(Gravity.CENTER);
        CinemaUi.card(this, subtitleView);
        subtitleView.setPadding(dp(14), dp(17), dp(14), dp(17));
        subtitleView.setMinHeight(dp(142));
        // Do not continuously interrupt TalkBack while AD is playing. Announcements are opt-in.
        subtitleView.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_NONE);
        attachFullscreenGesture(subtitleView, null);
        subtitleSection.addView(subtitleView);
        subtitleSection.addView(CinemaUi.caption(this, getString(R.string.subtitle_hint)));
        Button fullscreen = button(getString(R.string.fullscreen_button), false);
        fullscreen.setOnClickListener(v -> enterSubtitleFullscreen());
        subtitleSection.addView(fullscreen);
        subtitleShiftSlot = new LinearLayout(this);
        subtitleShiftSlot.setOrientation(LinearLayout.VERTICAL);
        subtitleSection.addView(subtitleShiftSlot, CinemaUi.listItem(this));
        root.addView(subtitleSection);
        updateSubtitleAccessibilityDescription("");
        timingHelpView = CinemaUi.caption(this, getString(R.string.timing_player_help));
        timingHelpView.setVisibility(View.GONE);
        root.addView(timingHelpView);

        diagnosticsToggle = button(getString(R.string.show_advanced), false);
        ((LinearLayout.LayoutParams) diagnosticsToggle.getLayoutParams()).topMargin =
                dp(CinemaUi.SECTION_GAP);
        diagnosticsPanel = new LinearLayout(this);
        diagnosticsPanel.setOrientation(LinearLayout.VERTICAL);
        diagnosticsPanel.setVisibility(View.GONE);
        diagnosticsToggle.setOnClickListener(
                v -> {
                    boolean open = diagnosticsPanel.getVisibility() != View.VISIBLE;
                    diagnosticsPanel.setVisibility(open ? View.VISIBLE : View.GONE);
                    diagnosticsToggle.setText(
                            open ? R.string.hide_advanced : R.string.show_advanced);
                });
        root.addView(diagnosticsToggle);
        root.addView(diagnosticsPanel);
        // Diagnostics are a developer tool: only debug builds show them. They stay in English.
        boolean debuggable = (getApplicationInfo().flags & ApplicationInfo.FLAG_DEBUGGABLE) != 0;
        if (!debuggable) diagnosticsToggle.setVisibility(View.GONE);
        diagnosticsPanel.addView(CinemaUi.sectionHeading(this, "Diagnostics"));
        metricsView = text("No microphone match yet.", 17, SUBTEXT, false);
        diagnosticsPanel.addView(metricsView);
        outputDiagnosticsView = text("Actual output: not playing", 16, SUBTEXT, false);
        diagnosticsPanel.addView(outputDiagnosticsView);
        adStatusView = text("AD: no audio loaded", 18, ACCENT, true);
        adStatusView.setAccessibilityLiveRegion(View.ACCESSIBILITY_LIVE_REGION_NONE);
        diagnosticsPanel.addView(adStatusView);
        adProgressView = text("AD playback position: --", 16, SUBTEXT, false);
        diagnosticsPanel.addView(adProgressView);
        diagnosticsPanel.addView(
                text("Test AD without synchronization (position in seconds)", 16, SUBTEXT, true));
        testPositionInput = new EditText(this);
        testPositionInput.setText("60");
        testPositionInput.setSingleLine(true);
        testPositionInput.setInputType(
                android.text.InputType.TYPE_CLASS_NUMBER
                        | android.text.InputType.TYPE_NUMBER_FLAG_DECIMAL);
        CinemaUi.styleInput(testPositionInput);
        testPositionInput.setContentDescription("Position in AD file to test, seconds");
        diagnosticsPanel.addView(testPositionInput);
        testAdButton = button("Test AD audio (10 seconds)", false);
        testAdButton.setOnClickListener(
                v -> {
                    if (session == null) return;
                    if (session.isAdTestActive()) session.stopAdTest("AD test stopped");
                    else session.startAdTest(testPositionInput.getText().toString());
                });
        diagnosticsPanel.addView(testAdButton);
        // The AD test stops listening; this starts it again without reopening the film.
        Button listen = button("Start or stop listening", false);
        listen.setOnClickListener(
                v -> {
                    if (session != null && session.isListening()) session.stopListening();
                    else startListeningWithPermission();
                });
        diagnosticsPanel.addView(listen);
        Button previewSub = button("Preview subtitles at test position", false);
        previewSub.setOnClickListener(v -> previewSubtitlesAtTestPosition());
        diagnosticsPanel.addView(previewSub);
        Button export = button("Export test log (CSV)", false);
        export.setOnClickListener(v -> exportLog());
        diagnosticsPanel.addView(export);
        TextView footnote = CinemaUi.caption(this, getString(R.string.player_footnote));
        footnote.setTextSize(14);
        footnote.setPadding(0, dp(20), 0, 0);
        root.addView(footnote);
        // Dedicated immersive subtitle surface, separate from the manual controls.
        // Android's configChanges setting prevents a rotation from tearing down the screen.
        FrameLayout content = new FrameLayout(this);
        content.setBackgroundColor(BLACK);
        content.addView(scroll, new FrameLayout.LayoutParams(-1, -1));
        fullscreenSubtitleLayer = new FrameLayout(this);
        fullscreenSubtitleLayer.setBackgroundColor(Color.BLACK);
        fullscreenSubtitleLayer.setVisibility(View.GONE);
        fullscreenSubtitleView = text("", subtitleSizeSp, Color.WHITE, true);
        fullscreenSubtitleView.setGravity(Gravity.CENTER);
        fullscreenSubtitleView.setBackgroundColor(Color.BLACK);
        fullscreenSubtitleView.setPadding(dp(30), dp(18), dp(30), dp(18));
        applyFullscreenSize();
        subtitleControls =
                new SubtitleControlBar(
                        this,
                        new SubtitleControlBar.Listener() {
                            @Override
                            public void onShift(int deltaMs) {
                                if (subtitleShift != null) subtitleShift.step(deltaMs);
                                subtitleControls.show();
                            }

                            @Override
                            public void onResize(int direction) {
                                resizeSubtitles(direction);
                                subtitleControls.show();
                            }
                        });
        subtitleControls.setValues(0, subtitleSizeSp);
        attachFullscreenGesture(fullscreenSubtitleView, subtitleControls::toggle);
        fullscreenSubtitleView.setContentDescription(getString(R.string.fullscreen_description));
        fullscreenSubtitleView.setAccessibilityDelegate(
                new View.AccessibilityDelegate() {
                    @Override
                    public void onInitializeAccessibilityNodeInfo(
                            View host, AccessibilityNodeInfo info) {
                        super.onInitializeAccessibilityNodeInfo(host, info);
                        info.addAction(
                                new AccessibilityNodeInfo.AccessibilityAction(
                                        R.id.action_show_controls,
                                        getString(R.string.fullscreen_show_controls)));
                    }

                    @Override
                    public boolean performAccessibilityAction(View host, int action, Bundle args) {
                        if (action == R.id.action_show_controls) {
                            subtitleControls.show();
                            return true;
                        }
                        return super.performAccessibilityAction(host, action, args);
                    }
                });
        fullscreenSubtitleLayer.addView(
                fullscreenSubtitleView, new FrameLayout.LayoutParams(-1, -1));
        subtitleControls.attachTo(fullscreenSubtitleLayer);
        content.addView(fullscreenSubtitleLayer, new FrameLayout.LayoutParams(-1, -1));
        setContentView(content);
        CinemaUi.edgeToEdge(this, scroll);
    }

    /** Shows the sections for the tracks this film has: AD, subtitles, or both. */
    private void showTrackSections(boolean hasAd, boolean hasSubtitles) {
        adToggle.setVisibility(hasAd ? View.VISIBLE : View.GONE);
        routingView.setVisibility(hasAd ? View.VISIBLE : View.GONE);
        adShiftSlot.setVisibility(hasAd ? View.VISIBLE : View.GONE);
        subtitleSection.setVisibility(hasSubtitles ? View.VISIBLE : View.GONE);
        timingHelpView.setVisibility(hasAd || hasSubtitles ? View.VISIBLE : View.GONE);
    }

    private void showAdEnabled(boolean enabled) {
        adToggle.setText(enabled ? R.string.ad_toggle_on : R.string.ad_toggle_off);
        CinemaUi.setPrimary(adToggle, enabled);
    }

    /** Changes the fullscreen text size and keeps it as the new default, like the setting. */
    private void resizeSubtitles(int direction) {
        subtitleSizeSp = CinemaPreferences.nextSubtitleSize(subtitleSizeSp, direction);
        applyFullscreenSize();
        CinemaPreferences.get(this)
                .edit()
                .putInt(CinemaPreferences.SUBTITLE_SIZE, subtitleSizeSp)
                .apply();
        subtitleControls.setValues(
                subtitleShift == null ? 0 : subtitleShift.totalMs(), subtitleSizeSp);
    }

    /**
     * Double-tap on the subtitle surface toggles fullscreen; TalkBack's Activate action uses
     * performClick. A single tap runs onSingleTap, if there is one.
     */
    private void attachFullscreenGesture(TextView target, Runnable onSingleTap) {
        GestureDetector detector =
                new GestureDetector(
                        this,
                        new GestureDetector.SimpleOnGestureListener() {
                            @Override
                            public boolean onDown(MotionEvent event) {
                                return true;
                            }

                            @Override
                            public boolean onSingleTapConfirmed(MotionEvent event) {
                                if (onSingleTap != null) onSingleTap.run();
                                return true;
                            }

                            @Override
                            public boolean onDoubleTap(MotionEvent event) {
                                target.performClick();
                                return true;
                            }
                        });
        target.setOnClickListener(v -> toggleSubtitleFullscreen());
        target.setOnTouchListener(
                (v, event) -> {
                    detector.onTouchEvent(event);
                    // Consume even the first tap: Android must not interpret it as a click.
                    // A real two-tap gesture invokes performClick from onDoubleTap.
                    return true;
                });
    }

    private void toggleSubtitleFullscreen() {
        if (subtitleFullscreen) exitSubtitleFullscreen();
        else enterSubtitleFullscreen();
    }

    private void enterSubtitleFullscreen() {
        if (subtitleFullscreen || fullscreenSubtitleLayer == null) return;
        previousOrientationRequest = getRequestedOrientation();
        previousDisplayOrientation = getResources().getConfiguration().orientation;
        previousUiVisibility = getWindow().getDecorView().getSystemUiVisibility();
        subtitleFullscreen = true;
        // Someone reading subtitles doesn't touch the phone, so the screen must not time out.
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        fullscreenSubtitleView.setText(subtitleView.getText());
        updateSubtitleAccessibilityDescription(subtitleView.getText().toString());
        manualScroll.setVisibility(View.GONE);
        fullscreenSubtitleLayer.setVisibility(View.VISIBLE);
        getWindow()
                .getDecorView()
                .setSystemUiVisibility(
                        View.SYSTEM_UI_FLAG_FULLSCREEN
                                | View.SYSTEM_UI_FLAG_HIDE_NAVIGATION
                                | View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY
                                | View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                                | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
                                | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN);
        setRequestedOrientation(ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE);
        fullscreenSubtitleView.requestFocus();
    }

    private void exitSubtitleFullscreen() {
        if (!subtitleFullscreen) return;
        subtitleFullscreen = false;
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        subtitleControls.hide();
        fullscreenSubtitleLayer.setVisibility(View.GONE);
        manualScroll.setVisibility(View.VISIBLE);
        getWindow().getDecorView().setSystemUiVisibility(previousUiVisibility);
        // Return to portrait when that was the prior player orientation; otherwise
        // honor the Activity's original rotation preference.
        int restore =
                previousDisplayOrientation == Configuration.ORIENTATION_PORTRAIT
                        ? ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
                        : previousOrientationRequest;
        setRequestedOrientation(restore);
        subtitleView.requestFocus();
    }

    private void updateSubtitleAccessibilityDescription(String text) {
        String cue = text.isEmpty() ? getString(R.string.no_subtitle_here) : text;
        subtitleView.setContentDescription(getString(R.string.subtitle_cue_description, cue));
        if (fullscreenSubtitleView != null)
            fullscreenSubtitleView.setContentDescription(
                    getString(R.string.fullscreen_cue_description, cue));
    }

    @Override
    public void onBackPressed() {
        if (subtitleFullscreen) exitSubtitleFullscreen();
        else super.onBackPressed();
    }

    /**
     * Fullscreen subtitles use the chosen size, and only shrink when a long subtitle wouldn't fit
     * on the screen at that size.
     */
    private void applyFullscreenSize() {
        if (fullscreenSubtitleView == null) return;
        fullscreenSubtitleView.setAutoSizeTextTypeUniformWithConfiguration(
                Math.min(18, subtitleSizeSp), subtitleSizeSp, 2, TypedValue.COMPLEX_UNIT_SP);
    }

    private void showCue(String cue) {
        if (cue.equals(lastCueDisplayed)) return;
        lastCueDisplayed = cue;
        subtitleView.setText(cue);
        if (fullscreenSubtitleView != null) fullscreenSubtitleView.setText(cue);
        updateSubtitleAccessibilityDescription(cue);
    }

    private void previewSubtitlesAtTestPosition() {
        if (session == null) return;
        try {
            double at =
                    Double.parseDouble(
                            testPositionInput.getText().toString().trim().replace(',', '.'));
            String cue = session.cueAt(at);
            if (cue == null) {
                toast("Load an SRT or VTT first");
                return;
            }
            showCue(cue.isEmpty() ? "No SDH cue at that position" : cue);
            lastCueDisplayed = null; // Ensure the next clock update takes authority.
        } catch (NumberFormatException ex) {
            toast("Enter a valid test position in seconds");
        }
    }

    @Override
    protected void onActivityResult(int request, int result, Intent intent) {
        super.onActivityResult(request, result, intent);
        if (result != RESULT_OK || intent == null || intent.getData() == null) return;
        Uri uri = intent.getData();
        if (request == EXPORT_LOG && session != null) {
            final String snapshot = session.logSnapshot();
            background.execute(
                    () -> {
                        try (OutputStream out = getContentResolver().openOutputStream(uri)) {
                            if (out == null) throw new IOException("Cannot open output file");
                            out.write(snapshot.getBytes(StandardCharsets.UTF_8));
                            handler.post(() -> toast("Test log exported"));
                        } catch (Exception e) {
                            handler.post(() -> toast("Export failed: " + e.getMessage()));
                        }
                    });
        }
    }

    private void startListeningWithPermission() {
        if (session == null || !session.hasFingerprint()) {
            toast(getString(R.string.select_fingerprint_first));
            return;
        }
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO)
                != PackageManager.PERMISSION_GRANTED) {
            requestPermissions(new String[] {Manifest.permission.RECORD_AUDIO}, MIC_PERMISSION);
            return;
        }
        // Microphone foreground services may only start while this screen is visible.
        if (foreground) session.startListening();
    }

    @Override
    public void onRequestPermissionsResult(int code, String[] permissions, int[] grants) {
        super.onRequestPermissionsResult(code, permissions, grants);
        if (code != MIC_PERMISSION) return;
        if (grants.length > 0 && grants[0] == PackageManager.PERMISSION_GRANTED) {
            // Android delivers this result while the screen is still paused, before onResume.
            if (foreground) startListeningWithPermission();
            else startWhenVisible = true;
        } else if (session != null) {
            // The session holds the status; one set only on the screen is overwritten by render().
            session.setStatus(getString(R.string.mic_permission_required), CinemaUi.Tone.ERROR);
        }
    }

    /** Copies the session's state onto the screen. */
    private void render() {
        if (session == null) return;
        if (!session.statusText().equals(shownStatus))
            setStatus(session.statusText(), session.statusTone());
        timeView.setText(session.timeText());
        String route = session.routeText();
        if (!route.contentEquals(routingView.getText())) {
            routingView.setText(route);
            routingView.setTextColor(session.routeWarning() ? CinemaUi.WARNING : WHITE);
            if (routingView.getVisibility() == View.VISIBLE && foreground)
                routingView.announceForAccessibility(route);
        }
        // While listening, the session decides the subtitle. When it stops, the box is cleared;
        // after that, a preview from the diagnostics stays until listening starts again.
        boolean listening = session.isListening();
        if (listening) showCue(session.currentCue());
        else if (wasListening) showCue("");
        wasListening = listening;
        metricsView.setText(session.metricsText());
        outputDiagnosticsView.setText(session.outputDiagnosticsText());
        adStatusView.setText(session.adStatusText());
        adProgressView.setText(session.adProgressText());
        testAdButton.setText(
                session.isAdTestActive() ? "Stop AD test" : "Test AD audio (10 seconds)");
    }

    private final Runnable ticker =
            new Runnable() {
                @Override
                public void run() {
                    render();
                    handler.postDelayed(this, 250);
                }
            };

    private void exportLog() {
        Intent i = new Intent(Intent.ACTION_CREATE_DOCUMENT);
        i.addCategory(Intent.CATEGORY_OPENABLE);
        i.setType("text/csv");
        i.putExtra(Intent.EXTRA_TITLE, "in-kino-test-log.csv");
        startActivityForResult(i, EXPORT_LOG);
    }

    private void toast(String s) {
        Toast.makeText(this, s, Toast.LENGTH_LONG).show();
    }

    @Override
    protected void onResume() {
        super.onResume();
        foreground = true;
        int saved =
                CinemaPreferences.get(this).getInt(CinemaPreferences.SUBTITLE_SIZE, subtitleSizeSp);
        if (saved != subtitleSizeSp) {
            subtitleSizeSp = saved;
            applyFullscreenSize();
            subtitleControls.setValues(
                    subtitleShift == null ? 0 : subtitleShift.totalMs(), subtitleSizeSp);
        }
        int mode =
                CinemaPreferences.get(this)
                                .getBoolean(CinemaPreferences.SUBTITLE_ANNOUNCEMENTS, false)
                        ? View.ACCESSIBILITY_LIVE_REGION_POLITE
                        : View.ACCESSIBILITY_LIVE_REGION_NONE;
        subtitleView.setAccessibilityLiveRegion(mode);
        fullscreenSubtitleView.setAccessibilityLiveRegion(mode);
        if (startWhenVisible && session != null && session.hasFingerprint()) {
            startWhenVisible = false;
            startListeningWithPermission();
        }
    }

    @Override
    protected void onPause() {
        super.onPause();
        foreground = false;
        // The session keeps the film clock, microphone, and AD running while the screen is off.
    }

    @Override
    protected void onDestroy() {
        unregisterReceiver(stopReceiver);
        handler.removeCallbacks(ticker);
        // Leaving the player ends the screening. When Android destroys the screen on its own, the
        // session carries on, and reopening the player picks it up again. Android may destroy a
        // closed screen only after the same film was opened again: the session then belongs to the
        // new screen and must not end.
        boolean ownsSession = session != null && session.detach(host);
        if (isFinishing() && ownsSession && service != null && service.session() == session)
            service.endSession();
        session = null;
        if (bound) unbindService(connection);
        bound = false;
        background.shutdownNow();
        super.onDestroy();
    }
}
