# TailsLab 本地补丁

`tools/tailslab` 是 [TailsLab](https://github.com/AndyGura/tailslab)（Apache-2.0）的
**submodule**，代码原样跟着上游走，我们不改它的源码。

这个目录放的是**必须改的那几处**，以补丁文件的形式保存 —— 上游更新之后重放一遍。

## 为什么需要补丁

上游有 10 处 Python 2 风格的异常写法：

```python
except AttributeError, IOError:          # Python 2 语法
```

Python 3 直接报 `SyntaxError: multiple exception types must be parenthesized`，
连 `import` 都过不去，工具完全跑不起来。正确写法是：

```python
except (AttributeError, IOError):
```

受影响的上游文件（9 个，13 处）：

```
config.py
library/utils/logging_setup.py
serializers/archives.py
serializers/bitmaps.py
serializers/common/chunk_export.py
serializers/common/three_d/gg_web_engine_exporter.py
serializers/geometries.py
serializers/maps.py
test/resources/test_games_directory.py
```

## 补丁列表

| 补丁 | 干什么 | 为什么不能直接改上游 |
|---|---|---|
| `0001-python3-except-syntax.patch` | 10 处 `except A, B:` → `except (A, B):` | 不改的话 Python 3 直接语法错误，工具跑不起来 |
| `0002-godot-gdignore.patch` | 在 TailsLab 根目录放一个空的 `.gdignore` | 本项目是 Godot 工程，Godot 会去扫 `tools/tailslab/` 里的 PNG / JSON（29 个文件），`.gdignore` 让它整棵子树跳过（项目里 terrain3d 的 brushes 也是这么处理的） |

`.gdignore` 那枚补丁是**空文件的新建补丁**，没有 `+++` 行 ——
`patch_files()` 从 `diff --git a/X b/X` 头里取路径，就是为了覆盖这种情况。

## 补丁怎么管理

| 规则 | 说明 |
|---|---|
| 编号前缀 | `0001-描述.patch`，按文件名顺序应用 |
| 一个补丁一件事 | 别把不相关的修改混进来 |
| 补丁要能重放 | 上游改了对应代码时补丁会打不上 —— 那说明要重新做适配，更新脚本会明确报出来 |
| 改完跑语法校验 | 更新脚本最后会 `ast.parse` 全部 `.py`，有语法错误直接失败 |

## 更新 TailsLab

```bash
make check_tailslab     # 只看上游有没有更新
make update_tailslab    # 更新 + 重放补丁 + 语法校验
```

> ⚠️ **新克隆必须先跑一次 `make update_tailslab`**：
> submodule 拉下来是**干净的上游代码**，本地补丁还没打上，
> 不跑这一步工具会撞回 Python 3 的语法错误（连 import 都过不去）。

脚本的行为：

1. 子模块里**只有补丁的改动** → 丢掉旧补丁、拉最新、重放新补丁；
2. 子模块里有**别的改动**（你自己改的）→ **直接停下报错，不动它**；
   宁可报错也不替你决定要不要丢；
3. 拉完重放一遍补丁，任何一个打不上就明确报出来；
4. 最后把所有 `.py` 过一遍 `ast.parse`，有语法错误就失败退出。

补丁打不上通常意味着上游改了那段代码 —— 那时要把补丁重做成适配上游的新版本，
而不是硬套。

## 怎么加一条补丁

在子模块里改完、验证能跑：

```bash
cd tools/tailslab
# ... 改代码 ...
git diff > ../tailslab_patches/0002-描述.patch
git checkout -- .          # 把子模块还原干净，补丁文件才是唯一的改动来源
```

然后 `make update_tailslab` 会自动把它应用上。
