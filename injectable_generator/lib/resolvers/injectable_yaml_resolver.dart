import 'dart:convert';

class InjectableYamlResolver {
  final List<String> _injectableYamlLines;

  InjectableYamlResolver(String yamlFileContent)
      : _injectableYamlLines = LineSplitter().convert(yamlFileContent).toList();

  static const _true = 'true';
  static const _false = 'false';
  static const _bools = [_true, _false];
  static const _anyWhitespace = r'\s+';
  static String _boolWithPrecedingColon(String bool) => ':.*($bool)';
  static bool _contains(String line, Pattern pattern) => line.toLowerCase().contains(pattern);

  /// Returns parsed map:
  ///   Key: interface providing micro module
  ///   Value: list of micro modules that shall be excluded from DI
  ///
  /// As proper yaml parsing is not being used, a fixed structure for the yaml file content will be assumed,
  /// e.g.:
  /// module_key:
  ///   implementing_module_1: false
  ///   implementing_module_2:
  ///     true
  ///
  /// The following algorithm was built upon the assumed syntax restriction above.
  Map<String, List<String>> get groupedExcludedModules {
    final result = <String, List<String>>{};
    final copiedLines = _injectableYamlLines.toList();

    var currentKey = '';
    for (final (lineIndex, line) in copiedLines.indexed) {
      // Line contains only a boolean value
      if (_bools.contains(line.trim().toLowerCase())) {
        continue;
      }

      // No preceding whitespaces <=> line contains some key module
      if (line.startsWith(RegExp(_anyWhitespace)) == false) {
        currentKey = line.trim().replaceAll(':', '');
        result[currentKey] = [];
        continue;
      }

      // If bool value has a preceding colon, assume that it is located on the same line as the
      // declared implementing module.

      // Ignore implementing modules when they shall be included. Only modules set to "false" will
      // be added as values to the result map corresponding to the superordinate module (key) to
      // remove them later in the code generation process.

      if (_contains(line, RegExp(_boolWithPrecedingColon(_true))) || _contains(copiedLines[lineIndex + 1], _true)) {
        continue;
      }

      // Lines whose content only consists of bool values ("true", "false") are ignored. Furthermore,
      // a key module cannot be at hand because of the existence of whitespaces as per the defined
      // syntax expectation. The currently evaluated implementing module must then be excluded, because
      // there has not been any [_true] value within the same line or the following.

      result[currentKey]!.add(line.split(':')[0].trim());
    }

    return result;
  }
}
