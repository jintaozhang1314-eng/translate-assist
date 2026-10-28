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

    private ScreenTranslation(List<String> originals, List<String> chinese) {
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
        if (originals.isEmpty() || segments.length() != originals.size()) throw new JSONException("段落数量不匹配");
        List<String> chinese = new ArrayList<>(Collections.nCopies(originals.size(), null));
        for (int i = 0; i < segments.length(); i++) {
            JSONObject segment = segments.getJSONObject(i);
            Object rawId = segment.get("id");
            if (!(rawId instanceof Number)) throw new JSONException("段落编号无效");
            int id = ((Number) rawId).intValue();
            if (((Number) rawId).doubleValue() != id || id < 0 || id >= originals.size() || chinese.get(id) != null)
                throw new JSONException("段落编号重复或越界");
            Object zh = segment.get("zh");
            if (!(zh instanceof String) || ((String) zh).trim().isEmpty()) throw new JSONException("缺少译文");
            chinese.set(id, ((String) zh).trim());
        }
        return new ScreenTranslation(originals, chinese);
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
