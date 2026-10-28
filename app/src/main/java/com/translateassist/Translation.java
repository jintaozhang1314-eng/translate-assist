package com.translateassist;

import org.json.JSONException;
import org.json.JSONObject;

final class Translation {
    final String explainZh, replyEn, replyZh;
    private Translation(String explain, String reply, String explanation) { explainZh = explain; replyEn = reply; replyZh = explanation; }
    static Translation parse(String content) throws JSONException {
        String trimmed = content.trim();
        if (!trimmed.startsWith("{") || !trimmed.endsWith("}")) throw new JSONException("需要 JSON 对象");
        org.json.JSONTokener tokener = new org.json.JSONTokener(trimmed);
        Object parsed = tokener.nextValue();
        if (!(parsed instanceof JSONObject) || tokener.nextClean() != 0) throw new JSONException("无效 JSON");
        JSONObject object = (JSONObject) parsed;
        String reply = field(object, "reply_en");
        if (reply.split("\\s+").length > 80) throw new JSONException("回复超过 80 词");
        return new Translation(field(object, "explain_zh"), reply, field(object, "reply_zh"));
    }
    private static String field(JSONObject object, String name) throws JSONException {
        Object value = object.get(name);
        if (!(value instanceof String) || ((String) value).trim().isEmpty()) throw new JSONException("缺少文本字段");
        return ((String) value).trim();
    }
}
