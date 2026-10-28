package com.translateassist;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;

/** Pair translations by stable IDs with the original captured locally, never model-echoed text. */
final class ScreenTranslation {
    final List<String> originals;
    final List<String> chinese;

    final List<Boolean> translated;

    ScreenTranslation(List<String> originals, List<String> chinese, List<Boolean> translated) {
        this.translated = Collections.unmodifiableList(new ArrayList<>(translated));
        this.originals = Collections.unmodifiableList(new ArrayList<>(originals));
        this.chinese = Collections.unmodifiableList(new ArrayList<>(chinese));
    }

    static List<String> paragraphs(String text) {
        List<String> result = new ArrayList<>();
        for (String line : text.split("\\r?\\n")) {
            String paragraph = line.trim();
            if (!paragraph.isEmpty()) result.add(paragraph);
        }
        return result;
    }

    static ScreenTranslation parse(String content, List<String> originals) throws JSONException {
        org.json.JSONTokener tokener = new org.json.JSONTokener(content.trim());
        Object parsed = tokener.nextValue();
        if (!(parsed instanceof JSONObject) || tokener.nextClean() != 0) throw new JSONException("需要 JSON 对象");
        JSONArray segments = ((JSONObject) parsed).getJSONArray("segments");
        List<String> chinese = new ArrayList<>(originals);
        List<Boolean> translated = new ArrayList<>(Collections.nCopies(originals.size(), false));
        for (int i = 0; i < segments.length(); i++) {
            JSONObject segment = segments.optJSONObject(i);
            if (segment == null) continue;
            Object rawId = segment.opt("id");
            if (!(rawId instanceof Number)) continue;
            int id = ((Number) rawId).intValue();
            if (((Number) rawId).doubleValue() != id || id < 0 || id >= originals.size() || translated.get(id)) continue;
            Object zh = segment.opt("zh");
            if (!(zh instanceof String) || ((String) zh).trim().isEmpty()) continue;
            chinese.set(id, ((String) zh).trim()); translated.set(id, true);
        }
        return new ScreenTranslation(originals, chinese, translated);
    }

    static ScreenTranslation fallback(List<String> originals) {
        return new ScreenTranslation(originals, originals, Collections.nCopies(originals.size(), false));
    }

    int missingCount() {
        int count=0;
        for (boolean matched:translated) if (!matched) count++;
        return count;
    }

    String copyText() {
        StringBuilder result = new StringBuilder();
        for (int i = 0; i < originals.size(); i++) {
            if (i > 0) result.append("\n\n");
            result.append(originals.get(i)).append('\n').append(chinese.get(i));
        }
        return result.toString();
    }
}
