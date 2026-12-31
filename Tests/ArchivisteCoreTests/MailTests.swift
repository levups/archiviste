import Foundation
import PDFKit
import Testing
@testable import ArchivisteCore

private func mail(_ pdf: Data, crlf: Bool = false) -> String {
    let b64 = pdf.base64EncodedString(options: .lineLength76Characters).replacingOccurrences(of: "\r\n", with: "\n")
    let s = """
        From: =?UTF-8?Q?Soci=C3=A9t=C3=A9_X?= <billing@x.example>
        Subject: =?UTF-8?B?Vm90cmUgZmFjdHVyZQ==?=
         =?UTF-8?Q?_n=C2=B01?=
        Date: Mon, 30 Nov 2026 10:00:00 +0100
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="outer"

        --outer
        Content-Type: multipart/alternative; boundary=inner

        --inner
        Content-Type: text/plain; charset=utf-8
        Content-Transfer-Encoding: quoted-printable

        Bonjour, voici votre re=C3=A7u.
        --inner
        Content-Type: text/html; charset="utf-8"
        Content-Transfer-Encoding: quoted-printable

        <html><head><style>p { color: red }</style></head><body><p>Montant&nbsp;: 12,00&nbsp;&euro;</p>=
        <table><tr><td>Total</td><td>12,00</td></tr></table><p>&amp;lt;fin&amp;gt;</p></body></html>
        --inner--
        --outer
        Content-Type: application/octet-stream
        Content-Disposition: attachment;
         filename*=utf-8''Facture%20n%C2%B01.pdf
        Content-Transfer-Encoding: base64

        \(b64)
        --outer--

        """
    return crlf ? s.replacingOccurrences(of: "\n", with: "\r\n") : s
}

@Test func undecodablePDFIsNotAnEmptyInvoice() {
    let message = MailMessage(source: """
        Content-Type: application/pdf
        Content-Transfer-Encoding: base64

        A
        """)
    #expect(message.pdfs.isEmpty)
    #expect(MailImport.outcome(message, bodyAsPDF: false) == .toFetch)
    #expect(MailImport.outcome(message, bodyAsPDF: true) == .toFetch)
}

@Test func decodedBytesWithoutAPDFHeaderStillNeedRecovery() {
    // YQ== decodes successfully to one byte.
    let declared = MailMessage(source: """
        Content-Type: application/pdf
        Content-Transfer-Encoding: base64

        YQ==
        """)
    let named = MailMessage(source: mail(Data("a".utf8)))
    let error = MailMessage(source: mail(Data("Error processing %PDF-1.7 file".utf8)))
    for message in [declared, named, error] {
        #expect(message.pdfs.isEmpty)
        #expect(MailImport.outcome(message, bodyAsPDF: true) == .toFetch)
    }
}

@Test func allowLeadingBytesBeforeThePDFHeader() {
    let payload = Data("\u{FEFF} \n".utf8) + MailImport.textPDF("Facture")
    let message = MailMessage(source: mail(payload))
    #expect(message.pdfs.first?.data == payload)
}

@Test func keepTheReadableAttachmentBesideABrokenOne() {
    let pdf = Data("%PDF-1".utf8)
    let source = mail(pdf).replacingOccurrences(of: "--outer--", with: """
        --outer
        Content-Type: application/pdf
        Content-Transfer-Encoding: base64

        A
        --outer--
        """)
    let message = MailMessage(source: source)
    #expect(message.pdfs.map(\.data) == [pdf])
    let outcome = MailImport.outcome(message, bodyAsPDF: true)
    #expect(outcome == .files(message.pdfs))
    #expect(outcome.label(for: message) == MailImport.toFetchLabel)
}

@Test func missingParameterNameDoesNotDiscardOtherFields() {
    let (_, values) = MailMessage.parameters("application/pdf; *=bad; **=bad; name=invoice.pdf")
    #expect(values == ["name": "invoice.pdf"])
}

@Test(arguments: [false, true])
func `a MIME mail: headers, attached PDF and the HTML’s text`(crlf: Bool) throws {
    let pdf = MailImport.textPDF("Facture")
    let m = MailMessage(source: mail(pdf, crlf: crlf))
    #expect(MailImport.outcome(m, bodyAsPDF: false).label(for: m) == MailImport.doneLabel)
    #expect(m.subject == "Votre facture n°1")
    #expect(m.from == "Société X <billing@x.example>")
    #expect(m.date == "Mon, 30 Nov 2026 10:00:00 +0100")
    #expect(m.pdfs == [MailMessage.Attachment(filename: "Facture n°1.pdf", data: pdf)])
    #expect(m.text.contains("Montant : 12,00 €"))
    #expect(m.text.contains("Total 12,00"))
    #expect(m.text.contains("&lt;fin&gt;"))  // "&amp;lt;" is text, not a tag
    #expect(!m.text.contains("color"))
    #expect(MailImport.outcome(m, bodyAsPDF: true) == .files(m.pdfs))  // its PDFs, never the body as well
}

@Test func `a mail without a PDF: to fetch, or its text as a PDF`() throws {
    let source = """
        From: Boutique <shop@example.com>
        Subject: =?ISO-8859-1?Q?Votre_re=E7u?=
        Content-Type: text/plain; charset=ISO-8859-1
        Content-Transfer-Encoding: quoted-printable

        Merci pour votre achat, d=E9j=E0 pay=E9.
        """
    let m = MailMessage(source: source)
    #expect(m.subject == "Votre reçu")
    #expect(m.pdfs.isEmpty)
    #expect(m.text == "Merci pour votre achat, déjà payé.")
    #expect(MailImport.outcome(m, bodyAsPDF: false) == .toFetch)
    guard case .files(let files) = MailImport.outcome(m, bodyAsPDF: true) else { Issue.record("no PDF"); return }
    #expect(files.map(\.filename) == ["Votre reçu.pdf"])
    let text = try #require(PDFDocument(data: files[0].data)?.string)
    #expect(text.contains("Objet : Votre reçu"))
    #expect(text.contains("Merci pour votre achat"))
}

@Test func `a long mail as a PDF spans several pages`() throws {
    let long = (1...400).map { "Ligne \($0)" }.joined(separator: "\n")
    let doc = try #require(PDFDocument(data: MailImport.textPDF(long)))
    #expect(doc.pageCount > 1)
    #expect(doc.string?.contains("Ligne 400") == true)
}

@Test func multipartBoundaryAndWrappedBase64() {
    let source = """
        Content-Type: multipart/mixed; boundary="a.b+1"

        preamble
        --a.b+1
        Content-Type: text/plain

        Before --a.b+1
        --a.b+1-more
        After
        --a.b+1
        Content-Type: application/pdf; name="Invoice.pdf"
        Content-Transfer-Encoding: base64

        JVBE
        Ri 0x
        --a.b+1--
        ignored
        """
    let message = MailMessage(source: source)
    #expect(message.text == "Before --a.b+1\n--a.b+1-more\nAfter")
    #expect(message.pdfs == [.init(filename: "Invoice.pdf", data: Data("%PDF-1".utf8))])
}

@Test func missingClosingBoundaryKeepsTheLastPart() {
    let message = MailMessage(source: """
        Content-Type: multipart/mixed; boundary=example

        --example
        Content-Type: text/plain

        Bonjour 🌊
        --example
        Content-Type: application/pdf
        Content-Transfer-Encoding: base64

        JVBERi0x
        """)
    #expect(message.text == "Bonjour 🌊")
    #expect(message.pdfs.map(\.data) == [Data("%PDF-1".utf8)])
}

@Test func wrappedAttachmentsRoundTrip() {
    var seed: UInt64 = 1234
    for i in 0..<250 {
        var pdf = Data("%PDF-1.7\n".utf8)
        for _ in 0..<(i * 3) {
            seed = seed &* 6364136223846793005 &+ 1
            pdf.append(UInt8(seed >> 56))
        }
        let message = MailMessage(source: mail(pdf, crlf: i.isMultiple(of: 2)))
        #expect(message.pdfs.map(\.data) == [pdf])
    }
}

@Test func `file name of an attachment`() {
    #expect(MailMessage.pdfName("a/b:c.PDF", index: 1) == "a-b-c.pdf")
    #expect(MailMessage.pdfName("", index: 2) == "Pièce jointe 2.pdf")
    #expect(MailMessage.pdfName(".pdf", index: 1) == "Pièce jointe 1.pdf")
    #expect(MailMessage.pdfName("..secret", index: 1) == "secret.pdf")
}

@Test func `MIME parameters: quotes and RFC 2231 in pieces`() {
    let (type, p) = MailMessage.parameters(#"Application/PDF; name="a; b.pdf"; filename*0*=utf-8''Re%C3%A7u; filename*1=" final.pdf""#)
    #expect(type == "application/pdf")
    #expect(p["name"] == "a; b.pdf")
    #expect(p["filename"] == "Reçu final.pdf")
}

@Test func `config: Gmail labels`() throws {
    let json = #"{"mailLabels": [{"label": "Achats", "folder": "~/Achats", "since": "2026-12-01"}], "mailBodyAsPDF": true}"#
    let c = try JSONDecoder().decode(UserConfig.self, from: Data(json.utf8))
    #expect(c.mailLabels == [UserConfig.MailLabel(label: "Achats", folder: "~/Achats", since: "2026-12-01")])
    #expect(c.mailLabels[0].enabled)
    #expect(c.mailLabels[0].sinceDate == Day(2026, 12, 1)?.date())
    #expect(c.mailBodyAsPDF)
    #expect(UserConfig().mailLabels.isEmpty && !UserConfig().mailBodyAsPDF)
}
