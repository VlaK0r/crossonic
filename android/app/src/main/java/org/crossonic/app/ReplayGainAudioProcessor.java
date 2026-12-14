/*
 * Copyright 2026 Crossonic contributors.
 *
 * This Source Code Form is subject to the terms of the Mozilla Public
 * License, v. 2.0. If a copy of the MPL was not distributed with this
 * file, You can obtain one at https://mozilla.org/MPL/2.0/.
 */

package org.crossonic.app;

import android.os.Bundle;
import androidx.annotation.OptIn;
import androidx.media3.common.C;
import androidx.media3.common.MediaItem;
import androidx.media3.common.Timeline;
import androidx.media3.common.audio.AudioProcessor;
import androidx.media3.common.audio.BaseAudioProcessor;
import androidx.media3.common.util.UnstableApi;
import java.nio.ByteBuffer;

/**
 * Applies the current media item's ReplayGain to decoded PCM before it reaches the audio output.
 *
 * <p>The gain is resolved from the stream metadata when Media3 flushes the processor for a new
 * stream. This makes the new track's gain available to its first PCM buffer, without waiting for
 * the application-thread media-item transition callback.
 */
@OptIn(markerClass = UnstableApi.class)
public final class ReplayGainAudioProcessor extends BaseAudioProcessor {
    private final Object gainLock = new Object();
    private final Timeline.Period period = new Timeline.Period();
    private final Timeline.Window window = new Timeline.Window();

    private double replayGain = 1.0;
    private double targetVolume = 1.0;
    private volatile float outputGain = 1.0f;

    /** Updates ReplayGain immediately, for example when the user changes its settings. */
    public void setReplayGain(double replayGain) {
        synchronized (gainLock) {
            this.replayGain = isValidGain(replayGain) ? replayGain : 1.0;
            updateOutputGain();
        }
    }

    /** Updates the app's master volume while preserving the previous combined-volume limit. */
    public void setTargetVolume(double targetVolume) {
        synchronized (gainLock) {
            this.targetVolume = Double.isFinite(targetVolume)
                    ? Math.max(0.0, Math.min(1.0, targetVolume))
                    : 1.0;
            updateOutputGain();
        }
    }

    /** Returns the effective ReplayGain × master-volume multiplier. */
    public float getOutputGain() {
        return outputGain;
    }

    @Override
    protected AudioProcessor.AudioFormat onConfigure(AudioProcessor.AudioFormat inputAudioFormat) {
        // DefaultAudioSink converts decoded PCM to signed 16-bit PCM before this processor.
        // Leave any unexpected format untouched rather than failing playback.
        return inputAudioFormat.encoding == C.ENCODING_PCM_16BIT
                ? inputAudioFormat
                : AudioProcessor.AudioFormat.NOT_SET;
    }

    @Override
    protected void onFlush(AudioProcessor.StreamMetadata streamMetadata) {
        double nextReplayGain = 1.0;
        String mediaId = "unknown";

        Timeline timeline = streamMetadata.timeline;
        Object periodUid = streamMetadata.periodUid;
        if (!timeline.isEmpty() && periodUid != null) {
            int periodIndex = timeline.getIndexOfPeriod(periodUid);
            if (periodIndex != C.INDEX_UNSET) {
                timeline.getPeriod(periodIndex, period);
                timeline.getWindow(period.windowIndex, window);
                MediaItem mediaItem = window.mediaItem;
                if (mediaItem != null) {
                    mediaId = mediaItem.mediaId;
                    Bundle extras = mediaItem.mediaMetadata.extras;
                    if (extras != null && extras.containsKey(Mappings.EXTRA_REPLAY_GAIN)) {
                        double itemGain = extras.getDouble(Mappings.EXTRA_REPLAY_GAIN);
                        if (isValidGain(itemGain)) {
                            nextReplayGain = itemGain;
                        }
                    }
                }
            }
        }

        // onFlush runs as part of the audio processing pipeline's stream switch, before the
        // processor receives buffers belonging to the new stream.
        setReplayGain(nextReplayGain);
        CLog.debug(
                "ReplayGainAudioProcessor.onFlush",
                "Prepared ReplayGain " + nextReplayGain + " for " + mediaId,
                null);
    }

    @Override
    public void queueInput(ByteBuffer inputBuffer) {
        int remaining = inputBuffer.remaining();
        ByteBuffer outputBuffer = replaceOutputBuffer(remaining);
        float gain = outputGain;

        if (gain == 1.0f) {
            outputBuffer.put(inputBuffer);
        } else {
            while (inputBuffer.remaining() >= Short.BYTES) {
                int sample = inputBuffer.getShort();
                int adjusted = Math.round(sample * gain);
                adjusted = Math.max(Short.MIN_VALUE, Math.min(Short.MAX_VALUE, adjusted));
                outputBuffer.putShort((short) adjusted);
            }
            // PCM buffers are frame-aligned, so a trailing byte would indicate a broken input
            // format. Preserve it instead of silently dropping data if a decoder ever emits one.
            if (inputBuffer.hasRemaining()) {
                outputBuffer.put(inputBuffer);
            }
        }

        outputBuffer.flip();
    }

    @Override
    protected void onReset() {
        super.onReset();
        synchronized (gainLock) {
            replayGain = 1.0;
            updateOutputGain();
        }
    }

    private void updateOutputGain() {
        double combinedGain = targetVolume * replayGain;
        outputGain = (float) Math.max(0.0, Math.min(1.0, combinedGain));
    }

    private static boolean isValidGain(double gain) {
        return Double.isFinite(gain) && gain >= 0.0;
    }
}
