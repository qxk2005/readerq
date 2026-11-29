import 'package:flutter/material.dart';

enum MathStyle { display, text }

/// Pure Flutter 3.27+ 120Hz Vector LaTeX Typesetter (`Math.tex`)
/// Supports fractions (`\frac`), radicals (`\sqrt`), super/subscripts (`^` / `_`),
/// big operators (`\sum`, `\prod`, `\int`, `\lim`), matrices (`matrix`/`pmatrix`/`bmatrix`),
/// accents (`\hat`, `\bar`, `\vec`, `\tilde`), font styles (`\text`, `\mathbf`, `\mathrm`),
/// and 90+ Greek letters & mathematical operators — with zero fragile RenderBox mixins.
class Math extends StatelessWidget {
  final String expression;
  final MathStyle mathStyle;
  final TextStyle? textStyle;
  final Widget Function(Object error)? onErrorFallback;

  const Math._({
    super.key,
    required this.expression,
    required this.mathStyle,
    this.textStyle,
    this.onErrorFallback,
  });

  factory Math.tex(
    String expression, {
    Key? key,
    MathStyle mathStyle = MathStyle.display,
    TextStyle? textStyle,
    Widget Function(Object error)? onErrorFallback,
  }) {
    return Math._(
      key: key,
      expression: expression,
      mathStyle: mathStyle,
      textStyle: textStyle,
      onErrorFallback: onErrorFallback,
    );
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle = (textStyle ?? DefaultTextStyle.of(context).style).copyWith(
      fontFeatures: const [FontFeature.liningFigures()],
    );
    try {
      final nodes = _LatexParser(expression.trim()).parseSequence();
      return _renderNodes(nodes, baseStyle, mathStyle == MathStyle.display);
    } catch (e) {
      if (onErrorFallback != null) {
        return onErrorFallback!(e);
      }
      return Text(expression, style: baseStyle);
    }
  }
}

sealed class _TexNode {}

class _TextAtom extends _TexNode {
  final String text;
  final bool italic;
  final bool bold;
  _TextAtom(this.text, {this.italic = false, this.bold = false});
}

class _GroupNode extends _TexNode {
  final List<_TexNode> children;
  _GroupNode(this.children);
}

class _FracNode extends _TexNode {
  final _TexNode numerator;
  final _TexNode denominator;
  _FracNode(this.numerator, this.denominator);
}

class _SqrtNode extends _TexNode {
  final _TexNode? degree;
  final _TexNode radicand;
  _SqrtNode(this.degree, this.radicand);
}

class _ScriptNode extends _TexNode {
  final _TexNode base;
  final _TexNode? sup;
  final _TexNode? sub;
  final bool stackLimits;
  _ScriptNode(this.base, {this.sup, this.sub, this.stackLimits = false});
}

class _AccentNode extends _TexNode {
  final String mark;
  final _TexNode inner;
  _AccentNode(this.mark, this.inner);
}

class _MatrixNode extends _TexNode {
  final String env;
  final List<List<List<_TexNode>>> grid;
  _MatrixNode(this.env, this.grid);
}

class _LatexParser {
  final String s;
  int i = 0;

  _LatexParser(this.s);

  static const Map<String, String> _symbols = {
    'alpha': 'α',
    'beta': 'β',
    'gamma': 'γ',
    'delta': 'δ',
    'epsilon': 'ϵ',
    'varepsilon': 'ε',
    'zeta': 'ζ',
    'eta': 'η',
    'theta': 'θ',
    'vartheta': 'ϑ',
    'iota': 'ι',
    'kappa': 'κ',
    'lambda': 'λ',
    'mu': 'μ',
    'nu': 'ν',
    'xi': 'ξ',
    'pi': 'π',
    'rho': 'ρ',
    'sigma': 'σ',
    'tau': 'τ',
    'upsilon': 'υ',
    'phi': 'ϕ',
    'varphi': 'φ',
    'chi': 'χ',
    'psi': 'ψ',
    'omega': 'ω',
    'Gamma': 'Γ',
    'Delta': 'Δ',
    'Theta': 'Θ',
    'Lambda': 'Λ',
    'Xi': 'Ξ',
    'Pi': 'Π',
    'Sigma': 'Σ',
    'Upsilon': 'Υ',
    'Phi': 'Φ',
    'Psi': 'Ψ',
    'Omega': 'Ω',
    'sum': '∑',
    'prod': '∏',
    'int': '∫',
    'oint': '∮',
    'infty': '∞',
    'partial': '∂',
    'nabla': '∇',
    'pm': '±',
    'mp': '∓',
    'times': '×',
    'div': '÷',
    'cdot': '·',
    'cdots': '⋯',
    'ldots': '…',
    'dots': '…',
    'leq': '≤',
    'le': '≤',
    'geq': '≥',
    'ge': '≥',
    'neq': '≠',
    'ne': '≠',
    'approx': '≈',
    'equiv': '≡',
    'sim': '∼',
    'propto': '∝',
    'in': '∈',
    'notin': '∉',
    'subset': '⊂',
    'subseteq': '⊆',
    'cup': '∪',
    'cap': '∩',
    'emptyset': '∅',
    'forall': '∀',
    'exists': '∃',
    'rightarrow': '→',
    'to': '→',
    'leftarrow': '←',
    'leftrightarrow': '↔',
    'Rightarrow': '⇒',
    'Leftarrow': '⇐',
    'Leftrightarrow': '⇔',
    'mapsto': '↦',
    'langle': '⟨',
    'rangle': '⟩',
    'sin': 'sin',
    'cos': 'cos',
    'tan': 'tan',
    'log': 'log',
    'ln': 'ln',
    'exp': 'exp',
    'max': 'max',
    'min': 'min',
    'arg': 'arg',
    'lim': 'lim',
    'softmax': 'softmax',
  };

  static const Set<String> _bigOps = {'∑', '∏', '∫', '∮', 'lim', 'max', 'min'};

  void _skipWs() {
    while (i < s.length && (s[i] == ' ' || s[i] == '\t' || s[i] == '\n')) {
      i++;
    }
  }

  List<_TexNode> parseSequence({String? stopChar}) {
    final out = <_TexNode>[];
    while (i < s.length) {
      if (stopChar != null && s[i] == stopChar) {
        i++;
        break;
      }
      final node = _parseAtomWithScripts();
      if (node != null) out.add(node);
    }
    return out;
  }

  _TexNode? _parseAtomWithScripts() {
    _skipWs();
    if (i >= s.length) return null;
    final base = _parsePrimary();
    if (base == null) return null;

    _TexNode? sup;
    _TexNode? sub;
    while (i < s.length) {
      _skipWs();
      if (i < s.length && s[i] == '^') {
        i++;
        sup = _parsePrimary() ?? _TextAtom('');
      } else if (i < s.length && s[i] == '_') {
        i++;
        sub = _parsePrimary() ?? _TextAtom('');
      } else {
        break;
      }
    }
    if (sup == null && sub == null) return base;
    final isBigOp = base is _TextAtom && _bigOps.contains(base.text.trim());
    return _ScriptNode(base, sup: sup, sub: sub, stackLimits: isBigOp);
  }

  _TexNode? _parsePrimary() {
    _skipWs();
    if (i >= s.length) return null;
    final ch = s[i];

    if (ch == '{') {
      i++;
      return _GroupNode(parseSequence(stopChar: '}'));
    }
    if (ch == '}') {
      i++;
      return null;
    }
    if (ch == '\\') {
      i++;
      if (i >= s.length) return null;
      if (!RegExp(r'[a-zA-Z]').hasMatch(s[i])) {
        final escaped = s[i++];
        if (escaped == ',' || escaped == ';' || escaped == ' ') {
          return _TextAtom(' ');
        }
        if (escaped == '!') return null;
        return _TextAtom(escaped);
      }
      final start = i;
      while (i < s.length && RegExp(r'[a-zA-Z]').hasMatch(s[i])) {
        i++;
      }
      final cmd = s.substring(start, i);

      if (cmd == 'left' || cmd == 'right' || cmd == 'displaystyle') {
        if (cmd == 'left' || cmd == 'right') {
          _skipWs();
          if (i < s.length) {
            if (s[i] == '.') {
              i++;
              return null;
            }
            if (s[i] == '\\') return _parsePrimary();
            return _TextAtom(s[i++]);
          }
        }
        return _parsePrimary();
      }

      if (cmd == 'frac' || cmd == 'dfrac' || cmd == 'tfrac') {
        final numNode = _parsePrimary() ?? _TextAtom('');
        final denNode = _parsePrimary() ?? _TextAtom('');
        return _FracNode(numNode, denNode);
      }

      if (cmd == 'sqrt') {
        _skipWs();
        _TexNode? deg;
        if (i < s.length && s[i] == '[') {
          i++;
          deg = _GroupNode(parseSequence(stopChar: ']'));
        }
        final rad = _parsePrimary() ?? _TextAtom('');
        return _SqrtNode(deg, rad);
      }

      if (cmd == 'text' || cmd == 'mathrm' || cmd == 'operatorname') {
        _skipWs();
        if (i < s.length && s[i] == '{') {
          i++;
          final startTxt = i;
          int depth = 1;
          while (i < s.length && depth > 0) {
            if (s[i] == '{') depth++;
            if (s[i] == '}') depth--;
            i++;
          }
          return _TextAtom(s.substring(startTxt, i - 1));
        }
      }

      if (cmd == 'mathbf' || cmd == 'boldsymbol') {
        final inner = _parsePrimary();
        if (inner is _GroupNode) {
          return _GroupNode(inner.children
              .map((n) => n is _TextAtom
                  ? _TextAtom(n.text, bold: true, italic: false)
                  : n)
              .toList());
        }
        if (inner is _TextAtom) {
          return _TextAtom(inner.text, bold: true);
        }
        return inner;
      }

      if (cmd == 'hat' || cmd == 'bar' || cmd == 'vec' || cmd == 'tilde') {
        final mark = switch (cmd) {
          'hat' => '^',
          'bar' => '¯',
          'vec' => '→',
          _ => '~',
        };
        return _AccentNode(mark, _parsePrimary() ?? _TextAtom(''));
      }

      if (cmd == 'begin') {
        final envNode = _parsePrimary();
        String env = 'matrix';
        if (envNode is _GroupNode) {
          env = envNode.children
              .whereType<_TextAtom>()
              .map((e) => e.text)
              .join();
        }
        final endTag = '\\end{$env}';
        final endIdx = s.indexOf(endTag, i);
        if (endIdx != -1) {
          final body = s.substring(i, endIdx);
          i = endIdx + endTag.length;
          final rows = body
              .split(r'\\')
              .map((r) => r.trim())
              .where((r) => r.isNotEmpty)
              .map((rowStr) => rowStr
                  .split('&')
                  .map((cell) => _LatexParser(cell.trim()).parseSequence())
                  .toList())
              .toList();
          return _MatrixNode(env, rows);
        }
      }

      if (_symbols.containsKey(cmd)) {
        final sym = _symbols[cmd]!;
        return _TextAtom(sym);
      }
      return _TextAtom(cmd);
    }

    // Operators & digits vs italic math variables
    i++;
    final isItalicVar = RegExp(r'[a-zA-Z]').hasMatch(ch);
    final mapped = switch (ch) {
      '-' => ' − ',
      '+' => ' + ',
      '=' => ' = ',
      _ => ch,
    };
    return _TextAtom(mapped, italic: isItalicVar);
  }
}

Widget _renderNodes(List<_TexNode> nodes, TextStyle style, bool isDisplay) {
  if (nodes.isEmpty) return const SizedBox.shrink();
  if (nodes.length == 1) return _renderSingle(nodes.first, style, isDisplay);
  return Wrap(
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final n in nodes) _renderSingle(n, style, isDisplay),
    ],
  );
}

Widget _renderSingle(_TexNode node, TextStyle style, bool isDisplay) {
  final fs = style.fontSize ?? 16.0;
  switch (node) {
    case _TextAtom():
      return Text(
        node.text,
        style: style.copyWith(
          fontStyle: node.italic ? FontStyle.italic : FontStyle.normal,
          fontWeight: node.bold ? FontWeight.w700 : style.fontWeight,
        ),
      );
    case _GroupNode():
      return _renderNodes(node.children, style, isDisplay);
    case _FracNode():
      final childStyle = style.copyWith(fontSize: fs * (isDisplay ? 0.88 : 0.78));
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 3),
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _renderSingle(node.numerator, childStyle, false),
              ),
              Container(
                height: 1.15,
                color: style.color ?? Colors.black87,
                margin: const EdgeInsets.symmetric(vertical: 1.5),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 2),
                child: _renderSingle(node.denominator, childStyle, false),
              ),
            ],
          ),
        ),
      );
    case _SqrtNode():
      final radWidget = _renderSingle(node.radicand, style, false);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (node.degree != null)
              Transform.translate(
                offset: Offset(2, -fs * 0.45),
                child: _renderSingle(
                  node.degree!,
                  style.copyWith(fontSize: fs * 0.62),
                  false,
                ),
              ),
            Text('√', style: style.copyWith(fontSize: fs * 1.15)),
            Container(
              decoration: BoxDecoration(
                border: Border(
                  top: BorderSide(
                    color: style.color ?? Colors.black87,
                    width: 1.1,
                  ),
                ),
              ),
              padding: const EdgeInsets.only(top: 1, left: 1, right: 2),
              child: radWidget,
            ),
          ],
        ),
      );
    case _ScriptNode():
      final scriptStyle = style.copyWith(fontSize: fs * 0.68);
      if (node.stackLimits && isDisplay) {
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 2),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (node.sup != null) _renderSingle(node.sup!, scriptStyle, false),
              _renderSingle(
                  node.base, style.copyWith(fontSize: fs * 1.28), false),
              if (node.sub != null) _renderSingle(node.sub!, scriptStyle, false),
            ],
          ),
        );
      }
      return Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          _renderSingle(node.base, style, false),
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (node.sup != null)
                Transform.translate(
                  offset: Offset(0, -fs * 0.22),
                  child: _renderSingle(node.sup!, scriptStyle, false),
                ),
              if (node.sub != null)
                Transform.translate(
                  offset: Offset(0, fs * 0.16),
                  child: _renderSingle(node.sub!, scriptStyle, false),
                ),
            ],
          ),
        ],
      );
    case _AccentNode():
      return Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Transform.translate(
            offset: Offset(0, fs * 0.18),
            child: Text(
              node.mark,
              style: style.copyWith(fontSize: fs * 0.72, height: 0.7),
            ),
          ),
          _renderSingle(node.inner, style, false),
        ],
      );
    case _MatrixNode():
      final (leftDelim, rightDelim) = switch (node.env) {
        'pmatrix' => ('(', ')'),
        'bmatrix' => ('[', ']'),
        'Bmatrix' => ('{', '}'),
        'vmatrix' => ('|', '|'),
        _ => ('', ''),
      };
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (leftDelim.isNotEmpty)
            Text(leftDelim, style: style.copyWith(fontSize: fs * 1.35)),
          Table(
            defaultColumnWidth: const IntrinsicColumnWidth(),
            defaultVerticalAlignment: TableCellVerticalAlignment.middle,
            children: [
              for (final r in node.grid)
                TableRow(
                  children: [
                    for (final cell in r)
                      Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 6, vertical: 2),
                        child: Center(
                          child: _renderNodes(cell, style, false),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          if (rightDelim.isNotEmpty)
            Text(rightDelim, style: style.copyWith(fontSize: fs * 1.35)),
        ],
      );
  }
}
