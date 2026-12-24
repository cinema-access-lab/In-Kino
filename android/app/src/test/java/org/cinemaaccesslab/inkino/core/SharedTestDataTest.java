// SPDX-License-Identifier: Apache-2.0
package org.cinemaaccesslab.inkino.core;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;

import org.junit.Test;

import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.ByteOrder;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.List;

/** The Python, Java, and Swift fingerprint code must agree on the files in shared/testdata. */
public class SharedTestDataTest {
    // Gradle runs the tests in android/app.
    private static final Path DATA = Paths.get("../../shared/testdata");

    @Test
    public void landmarksAndMatchesAreAsRecorded() throws IOException {
        FingerprintReference reference =
                FingerprintReference.read(Files.newInputStream(DATA.resolve("film.csref")));
        LandmarkMatcher matcher = new LandmarkMatcher(reference);
        List<String> cases = lines("matches.csv");
        assertEquals(3, cases.size());
        for (String line : cases) {
            String[] expected = line.split(",");
            String excerpt = expected[0];
            short[] pcm = readPcm(DATA.resolve(excerpt + ".s16"));
            float[] samples = new float[pcm.length];
            for (int i = 0; i < pcm.length; i++) samples[i] = pcm[i] / 32768f;
            if (expected[1].equals("44100")) samples = LandmarkExtractor.downsample44100(pcm);

            Landmarks landmarks = LandmarkExtractor.extract(samples);
            List<String> records = lines(excerpt + ".landmarks.csv");
            String[] actual = new String[landmarks.size()];
            for (int i = 0; i < actual.length; i++)
                actual[i] =
                        landmarks.times[i] + "," + Integer.toUnsignedString(landmarks.hashes[i]);
            assertArrayEquals(excerpt, records.toArray(), actual);

            LandmarkMatcher.Result result = matcher.match(landmarks);
            assertEquals(excerpt, Boolean.parseBoolean(expected[2]), result.matched);
            if (result.matched)
                assertEquals(
                        excerpt, Double.parseDouble(expected[3]), result.queryStartSeconds, 1e-6);
            assertEquals(excerpt, Integer.parseInt(expected[4]), result.bestVotes);
            assertEquals(excerpt, Integer.parseInt(expected[5]), result.secondVotes);
            assertEquals(excerpt, Integer.parseInt(expected[6]), result.usable);
        }
    }

    private static List<String> lines(String file) throws IOException {
        List<String> lines = Files.readAllLines(DATA.resolve(file), StandardCharsets.UTF_8);
        return lines.subList(1, lines.size());
    }

    private static short[] readPcm(Path file) throws IOException {
        ByteBuffer bytes = ByteBuffer.wrap(Files.readAllBytes(file)).order(ByteOrder.LITTLE_ENDIAN);
        short[] samples = new short[bytes.remaining() / 2];
        bytes.asShortBuffer().get(samples);
        return samples;
    }
}
