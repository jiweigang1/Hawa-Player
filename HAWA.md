# HAWA 项目记忆

## Godot 语法检查

```bash
"/d/Software/Godot/4.7.2/Godot_v4.7.2-stable_win64.exe" --headless \
  --path "D:/Javaworks/Hawa-Player/app/godot" --check-only \
  --script "res://scripts/xxx.gd" 2>&1 | grep -viE \
  "openxr|xr[a-z]*enumerate|runtimemanifest|runtimeinterface|failed (querying|to load|find)|godot engine|godot will start|hmd was not detected|check logged errors"
```

- 静默 XR 无头噪音，但保留 `SCRIPT ERROR`/`Parse Error`。
- 不可用 `2>/dev/null`：语法错误也走 stderr，会被一并吞掉。
