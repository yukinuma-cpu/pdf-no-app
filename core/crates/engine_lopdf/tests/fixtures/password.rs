use lopdf::{dictionary, Document, Object, Stream};

pub fn sample(signed: bool) -> lopdf::Result<Vec<u8>> {
    let mut doc = Document::with_version("1.7");
    let pages = doc.new_object_id();
    let mut kids = Vec::new();
    for size in [20, 40] {
        let content = doc.add_object(Stream::new(
            dictionary! {},
            format!("0 0 {size} {size} re f").into_bytes(),
        ));
        let page = doc.add_object(dictionary! {
            "Type" => "Page",
            "Parent" => pages,
            "Contents" => content,
        });
        kids.push(Object::Reference(page));
    }
    doc.set_object(
        pages,
        dictionary! {
            "Type" => "Pages",
            "Kids" => kids,
            "Count" => 2,
            "MediaBox" => vec![0.into(), 0.into(), 200.into(), 200.into()],
            "Resources" => dictionary! {},
        },
    );
    let mut catalog = dictionary! { "Type" => "Catalog", "Pages" => pages };
    if signed {
        let sig = doc.add_object(dictionary! {
            "Type" => "Sig",
            "ByteRange" => vec![0.into(), 10.into(), 20.into(), 30.into()],
        });
        let field = doc.add_object(dictionary! { "FT" => "Sig", "V" => sig });
        catalog.set(
            "AcroForm",
            dictionary! { "Fields" => vec![Object::Reference(field)] },
        );
    }
    let root = doc.add_object(catalog);
    doc.trailer.set("Root", root);
    let mut bytes = Vec::new();
    doc.save_to(&mut bytes)?;
    Ok(bytes)
}
