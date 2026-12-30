package io.github.rikkachunibyo.rayliminal;

import java.util.HashMap;
import java.util.Map;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

final class PanelTasks {
    private static final Pattern DISPLAY = Pattern.compile("^\\s*Display #?(\\d+)\\b");
    private static final Pattern TASK = Pattern.compile("\\bTask\\{[^}]*?#(\\d+)\\b[^}]*?\\bmode=(\\w+)");
    private static final Pattern ACTIVITY_TASK = Pattern.compile("\\bt(\\d+)\\b");

    private PanelTasks() {}

    static final class Activity {
        final int id;
        final String mode;

        Activity(int id, String mode) {
            this.id = id;
            this.mode = mode;
        }
    }

    static Activity find(String dump, int id, String name) {
        String expectedDisplay = Integer.toString(id);
        boolean target = false;
        Map<Integer, String> taskModes = new HashMap<>();
        for (String line : dump.split("\n")) {
            Matcher header = DISPLAY.matcher(line);
            if (header.find()) {
                target = header.group(1).equals(expectedDisplay);
                taskModes.clear();
            }
            if (!target) continue;
            Matcher task = TASK.matcher(line);
            if (task.find()) taskModes.put(Integer.parseInt(task.group(1)), task.group(2));
            int activity = line.indexOf("ActivityRecord{");
            if (activity < 0 || !line.contains(" " + name + "/") || line.contains("finishing=true")) continue;
            Matcher taskId = ACTIVITY_TASK.matcher(line.substring(activity));
            if (!taskId.find()) return new Activity(-1, "");
            int number = Integer.parseInt(taskId.group(1));
            return new Activity(number, taskModes.getOrDefault(number, ""));
        }
        return null;
    }
}
