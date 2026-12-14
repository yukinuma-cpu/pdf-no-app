/**
 * Creates the support forms for "PDFのアプリ" (Japanese and English) and one
 * response spreadsheet, owned by the Google account that runs it.
 *
 * Run once from script.google.com: paste this file, run `setup`, approve the
 * requested permissions, then copy the two embed URLs from the execution log.
 * Running `setup` again does nothing once the forms exist.
 *
 * Responses older than RETENTION_DAYS are deleted from the forms and the
 * spreadsheet by a monthly trigger (privacy policy, section 12).
 */

const RETENTION_DAYS = 365;
const SITE = 'https://yukinuma-cpu.github.io/pdf-no-app';

const TEXT = {
  ja: {
    title: 'PDFのアプリ サポート',
    sheet: '日本語',
    description:
      '「PDFのアプリ」へのお問い合わせフォームです。日本語または英語で対応します。返信の時期や有無はお約束できません。\n' +
      'PDF ファイルの内容、パスワード、その他の個人情報は記入しないでください。\n' +
      '送信内容は Google フォームと Google スプレッドシートに保存され、対応完了後、原則として1年以内に削除します。\n' +
      'プライバシーポリシー: ' + SITE + '/privacy/',
    category: 'お問い合わせの種類',
    categories: ['不具合の報告', '使い方の質問', '購入・広告の削除', 'プライバシー・データ', 'ご要望', 'その他'],
    message: 'お問い合わせ内容',
    messageHelp: '発生した操作や画面、表示されたメッセージなどをお書きください。',
    email: '返信先のメールアドレス',
    emailError: 'メールアドレスの形式で入力してください。',
    platform: 'お使いの端末（任意）',
    platforms: ['Android', 'iPhone / iPad'],
    osVersion: 'OS のバージョン（任意）',
    appVersion: 'アプリのバージョン（任意）',
    appVersionHelp: 'アプリの「その他」の画面で確認できます。',
    consent: '確認事項',
    consentChoice: 'PDF の内容やパスワードなどの個人情報を記入していないこと、プライバシーポリシーを確認したことを確認しました',
    thanks: 'お問い合わせを受け付けました。内容を確認のうえ、必要に応じてご連絡します。',
  },
  en: {
    title: 'PDF no app Support',
    sheet: 'English',
    description:
      'Support form for "PDFのアプリ" (PDF no app). We reply in Japanese or English. We cannot promise when or whether we will reply.\n' +
      'Please do not include the contents of your PDF files, passwords or other personal information.\n' +
      'Your submission is stored in Google Forms and Google Sheets and, as a rule, deleted within one year after your inquiry is resolved.\n' +
      'Privacy policy: ' + SITE + '/privacy/en/',
    category: 'Topic',
    categories: ['Bug report', 'How to use', 'Purchases / removing ads', 'Privacy / data', 'Feature request', 'Other'],
    message: 'Your message',
    messageHelp: 'Describe what you did, the screen you were on and any message shown.',
    email: 'Email address for our reply',
    emailError: 'Enter a valid email address.',
    platform: 'Device (optional)',
    platforms: ['Android', 'iPhone / iPad'],
    osVersion: 'OS version (optional)',
    appVersion: 'App version (optional)',
    appVersionHelp: 'Shown on the "その他" (More) screen of the app.',
    consent: 'Confirmation',
    consentChoice: 'I have not included PDF contents, passwords or other personal information, and I have read the privacy policy',
    thanks: 'Thank you. We have received your message and will contact you if needed.',
  },
};

function setup() {
  const props = PropertiesService.getScriptProperties();
  if (props.getProperty('spreadsheetId')) {
    report_();
    return;
  }
  const spreadsheet = SpreadsheetApp.create('PDFのアプリ サポート 回答');
  const ja = buildForm_(TEXT.ja, spreadsheet);
  const en = buildForm_(TEXT.en, spreadsheet);
  props.setProperties({
    spreadsheetId: spreadsheet.getId(),
    formJa: ja.getId(),
    formEn: en.getId(),
  });
  // Drop the blank sheet SpreadsheetApp.create() adds.
  const blank = spreadsheet.getSheetByName('Sheet1') || spreadsheet.getSheetByName('シート1');
  if (blank && spreadsheet.getSheets().length > 1) spreadsheet.deleteSheet(blank);
  installTriggers_(spreadsheet);
  report_();
}

function buildForm_(t, spreadsheet) {
  const form = FormApp.create(t.title);
  form
    .setDescription(t.description)
    .setCollectEmail(false)
    .setAllowResponseEdits(false)
    .setShowLinkToRespondAgain(false)
    .setProgressBar(false)
    .setConfirmationMessage(t.thanks)
    .setAcceptingResponses(true);
  try {
    // Only Google Workspace accounts have this setting.
    form.setRequireLogin(false);
  } catch (e) {}
  if (typeof form.setPublished === 'function') form.setPublished(true);

  form.addListItem().setTitle(t.category).setChoiceValues(t.categories).setRequired(true);
  form.addParagraphTextItem().setTitle(t.message).setHelpText(t.messageHelp).setRequired(true);
  form
    .addTextItem()
    .setTitle(t.email)
    .setRequired(true)
    .setValidation(FormApp.createTextValidation().setHelpText(t.emailError).requireTextIsEmail().build());
  form.addMultipleChoiceItem().setTitle(t.platform).setChoiceValues(t.platforms);
  form.addTextItem().setTitle(t.osVersion);
  form.addTextItem().setTitle(t.appVersion).setHelpText(t.appVersionHelp);
  form.addCheckboxItem().setTitle(t.consent).setChoiceValues([t.consentChoice]).setRequired(true);

  form.setDestination(FormApp.DestinationType.SPREADSHEET, spreadsheet.getId());
  SpreadsheetApp.flush();
  const sheet = spreadsheet
    .getSheets()
    .find((s) => s.getFormUrl() && s.getFormUrl().indexOf(form.getId()) >= 0);
  if (sheet) sheet.setName(t.sheet);
  return form;
}

function installTriggers_(spreadsheet) {
  ScriptApp.getProjectTriggers().forEach((trigger) => ScriptApp.deleteTrigger(trigger));
  ScriptApp.newTrigger('purgeOldResponses').timeBased().onMonthDay(1).atHour(4).create();
  ScriptApp.newTrigger('notifyNewResponse').forSpreadsheet(spreadsheet).onFormSubmit().create();
}

/** Deletes responses older than RETENTION_DAYS from both forms and the sheet. */
function purgeOldResponses() {
  const props = PropertiesService.getScriptProperties();
  const cutoff = new Date(Date.now() - RETENTION_DAYS * 24 * 60 * 60 * 1000);
  ['formJa', 'formEn'].forEach((key) => {
    const form = FormApp.openById(props.getProperty(key));
    form
      .getResponses()
      .filter((response) => response.getTimestamp() < cutoff)
      .forEach((response) => form.deleteResponse(response.getId()));
  });
  const spreadsheet = SpreadsheetApp.openById(props.getProperty('spreadsheetId'));
  spreadsheet.getSheets().forEach((sheet) => {
    if (!sheet.getFormUrl()) return;
    const values = sheet.getRange(1, 1, Math.max(sheet.getLastRow(), 1), 1).getValues();
    for (let row = values.length; row >= 2; row--) {
      const timestamp = values[row - 1][0];
      if (timestamp instanceof Date && timestamp < cutoff) sheet.deleteRow(row);
    }
  });
}

/** Emails the script owner that a response arrived, without its contents. */
function notifyNewResponse(event) {
  const sheet = event.range.getSheet();
  MailApp.sendEmail(
    Session.getEffectiveUser().getEmail(),
    '[PDFのアプリ サポート] 新しいお問い合わせ（' + sheet.getName() + '）',
    '回答スプレッドシートを確認してください。\n' + sheet.getParent().getUrl()
  );
}

function report_() {
  const props = PropertiesService.getScriptProperties();
  ['formJa', 'formEn'].forEach((key) => {
    const form = FormApp.openById(props.getProperty(key));
    const url = form.getPublishedUrl();
    Logger.log('%s form: %s', key === 'formJa' ? 'Japanese' : 'English', url);
    Logger.log('%s embed: %s', key === 'formJa' ? 'Japanese' : 'English', url + (url.indexOf('?') >= 0 ? '&' : '?') + 'embedded=true');
  });
  Logger.log('Responses: %s', SpreadsheetApp.openById(props.getProperty('spreadsheetId')).getUrl());
}
