import '../src/rust/api/forms_api.dart';

abstract interface class FormStore {
  Future<List<FormFieldDto>> fields();
  Future<void> setText(String name, String value);
  Future<void> setChecked(String name, bool value);
  Future<void> setRadio(String name, String exportValue);
  Future<void> setChoice(String name, List<String> values);
}

class SessionFormStore implements FormStore {
  const SessionFormStore(this.session);

  final FormSession session;

  @override
  Future<List<FormFieldDto>> fields() => session.fields();

  @override
  Future<void> setText(String name, String value) =>
      session.setText(name: name, value: value);

  @override
  Future<void> setChecked(String name, bool value) =>
      session.setChecked(name: name, on_: value);

  @override
  Future<void> setRadio(String name, String exportValue) =>
      session.setRadio(name: name, exportValue: exportValue);

  @override
  Future<void> setChoice(String name, List<String> values) =>
      session.setChoice(name: name, values: values);
}
