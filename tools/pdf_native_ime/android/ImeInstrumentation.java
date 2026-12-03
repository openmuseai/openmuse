package com.openmuseai.qa.pdfime;

import android.app.Activity;
import android.app.Instrumentation;
import android.app.UiAutomation;
import android.accessibilityservice.AccessibilityServiceInfo;
import android.graphics.Rect;
import android.os.Bundle;
import android.os.SystemClock;
import android.view.InputDevice;
import android.view.MotionEvent;
import android.view.accessibility.AccessibilityNodeInfo;
import android.view.accessibility.AccessibilityWindowInfo;
import org.json.JSONArray;
import org.json.JSONObject;

/** Observes the actual QA app/IME windows; never calls a Flutter input API. */
public final class ImeInstrumentation extends Instrumentation {
  private Bundle arguments;
  private AccessibilityNodeInfo candidate;
  @Override public void onCreate(Bundle args) { super.onCreate(args); arguments = args; start(); }
  private void visit(AccessibilityNodeInfo node, JSONArray nodes) throws Exception {
    if (node == null) return;
    String pkg = String.valueOf(node.getPackageName());
    if (pkg.equals("com.openmuseai.mobile.acceptance") || pkg.equals("com.google.android.inputmethod.latin") || pkg.equals("com.baidu.input")) {
      Rect bounds = new Rect(); node.getBoundsInScreen(bounds);
      JSONObject value = new JSONObject();
      value.put("package", pkg); value.put("text", String.valueOf(node.getText()));
      value.put("description", String.valueOf(node.getContentDescription()));
      value.put("bounds", bounds.toShortString()); value.put("class", String.valueOf(node.getClassName()));
      nodes.put(value);
      if (!pkg.equals("com.openmuseai.mobile.acceptance") && ("中文".contentEquals(node.getText() == null ? "" : node.getText()) || "中文".contentEquals(node.getContentDescription() == null ? "" : node.getContentDescription()))) candidate = node;
    }
    for (int i = 0; i < node.getChildCount(); i++) visit(node.getChild(i), nodes);
  }
  @Override public void onStart() {
    Bundle output = new Bundle();
    try {
      UiAutomation automation = getUiAutomation(UiAutomation.FLAG_DONT_SUPPRESS_ACCESSIBILITY_SERVICES);
      AccessibilityServiceInfo info = automation.getServiceInfo();
      info.flags |= AccessibilityServiceInfo.FLAG_RETRIEVE_INTERACTIVE_WINDOWS | AccessibilityServiceInfo.FLAG_INCLUDE_NOT_IMPORTANT_VIEWS;
      automation.setServiceInfo(info);
      JSONArray nodes = new JSONArray();
      for (AccessibilityWindowInfo window : automation.getWindows()) visit(window.getRoot(), nodes);
      JSONObject result = new JSONObject(); result.put("nodes", nodes); result.put("chineseCandidate", candidate != null);
      if ("commit".equals(arguments.getString("action"))) {
        if (candidate == null) throw new IllegalStateException("Actual system Chinese candidate was not found");
        Rect rect = new Rect(); candidate.getBoundsInScreen(rect);
        long now = SystemClock.uptimeMillis();
        MotionEvent down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, rect.centerX(), rect.centerY(), 0);
        MotionEvent up = MotionEvent.obtain(now, now + 80, MotionEvent.ACTION_UP, rect.centerX(), rect.centerY(), 0);
        down.setSource(InputDevice.SOURCE_TOUCHSCREEN); up.setSource(InputDevice.SOURCE_TOUCHSCREEN);
        if (!automation.injectInputEvent(down, true) || !automation.injectInputEvent(up, true)) throw new IllegalStateException("Native candidate touch failed");
        down.recycle(); up.recycle(); result.put("candidateTouched", true);
      }
      output.putString("result", result.toString()); finish(Activity.RESULT_OK, output);
    } catch (Exception error) { output.putString("error", error.toString()); finish(Activity.RESULT_CANCELED, output); }
  }
}
