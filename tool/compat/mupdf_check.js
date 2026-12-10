/* global PDFDocument, scriptArgs, print */

function streamText(object) {
    var buffer = object.readStream();
    var text = "";
    for (var i = 0; i < buffer.length; ++i) {
        text += String.fromCharCode(buffer[i]);
    }
    return text;
}

var document = new PDFDocument(scriptArgs[0]);
var annotations = document.findPage(Number(scriptArgs[1]) - 1).Annots;
var result = [];
for (var i = 0; i < annotations.length; ++i) {
    var annotation = annotations[i];
    var item = {
        subtype: annotation.Subtype.asName(),
        contents: annotation.Contents.asString()
    };
    if (item.subtype === "FreeText") {
        var appearance = annotation.AP.N;
        item.appearance = streamText(appearance);
        // Resolve the font selected by the appearance, rather than the page font.
        var fontName = /\/([^\s]+)\s+[\d.]+\s+Tf\b/.exec(item.appearance);
        if (fontName) {
            var font = appearance.Resources.Font[fontName[1]];
            var embedded = font.DescendantFonts[0].FontDescriptor.FontFile3;
            if (embedded && embedded.isStream()) {
                item.cmap = streamText(font.ToUnicode);
            }
        }
    }
    result.push(item);
}
print("COMPAT_JSON " + JSON.stringify(result));
