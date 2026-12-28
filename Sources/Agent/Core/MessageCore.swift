import Foundation

/// "Send a message to Margit", without what to write (24 Dec 2026: the model made a text up instead of asking).
/// The app asks, and the next line is the text. Anything that already says what to write goes to the model.
/// The same rules as Android's MessageCore.java.
enum MessageCore {
    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.caseInsensitive]) }
    private static let lead = rx("^(?:(?:um+|uh+|hey|hi|please|ok|okay|now|and|then|just|qwen|can you|could you|would you|will you|"
        + "i want to|i wanna|i want you to|i need to|i need you to|i would like to|i['’]d like to|let me|let['’]s|bitte|kannst du|k[öo]nntest du|"
        + "ich m[öo]chte|ole hyv[äa]|voitko|voisitko|haluan|haluaisin)[\\s,]+)+")
    /// "Text Tom thanks": there "thanks" is the text, so it is only cut after a comma or "please".
    private static let tail = rx("(?:[\\s,]+(?:please(?:,? thanks|,? thank you)?|pls|plz|now|right now|for me|bitte|jetzt|nyt|heti)|,\\s*(?:thanks|thank you|kiitos)|(?<=lle|lleni|viesti)\\s+kiitos)$")
    private static let asking = rx("\\b(?:can|could|would|will) you\\b|^\\W*(?:voitko|voisitko|kannst du|k[öo]nntest du)\\b")
    private static let thing = "(?:text message|text|message|sms)", kind = "(?:(?:new|quick|short) )?\(thing)"
    private static let fiSend = "(?:l[äa]het(?:[äa]|t[äa][äa])|laita|laittaa|kirjoita|kirjoittaa|pist[äa])"
    private static let fiThing = "(?:(?:teksti)?viesti(?:n|[äa])?|tekstarin?)", deThing = "eine? (?:nachricht|sms)"
    private static let deFill = "(?:(?:bitte|mal|doch|noch|jetzt|gerne?|schnell|kurz|einfach|auch) )*"
    private static let orders = [
        rx("^(?:send|write|drop|make|compose|start|shoot) (?:an? |another )?\(kind) to (.+)$"),
        rx("^(?:send|write|drop|shoot) (?!an? |the (?:text|message|sms)\\b)(.+?) (?:an?|another) \(kind)$"),
        rx("^(?:text|message|sms) (.+)$"),
        rx("^\(fiSend) \(fiThing) (\\S+(?: \\S+)?lle(?:ni)?(?: ja \\S+lle(?:ni)?)?)$"),
        rx("^\(fiSend) (\\S+(?: \\S+)?lle(?:ni)?(?: ja \\S+lle(?:ni)?)?) \(fiThing)$"),
        rx("^(?:schicke?|sende|schreibe?) \(deFill)\(deThing) an (.+)$"),
        rx("^(?:schicke?|sende|schreibe?) \(deFill)(.+?) \(deFill)\(deThing)$"),
        rx("^\(deThing) an (.+?) (?:schicken|senden|schreiben)$"),
        rx("^(?!eine? )\(deFill)(.+?) \(deFill)\(deThing) (?:schicken|senden|schreiben)$"),
    ]
    /// After these a word in small letters is a name only when it is one of `people`: "text adventure", "write a message to customers".
    private static let loose = rx("^(?:write|make|compose|start|text|message|sms|kirjoita|kirjoittaa|schreibe?)\\b|\\bschreiben$")
    private static let people = rx("^(?:mum|mom|mummy|mommy|mama|mother|dad|daddy|papa|father|parents|wife|husband|partner|brother|sister|son|daughter|"
        + "grandma|grandpa|granny|aunt|uncle|cousin|boyfriend|girlfriend|(?:best )?friend|boss|neighbou?r|landlord|"
        + "(?:[äa]idille|is[äa]lle|vaimolle|miehelle|siskolle|veljelle|pojalle|tytt[äa]relle|mummolle|pomolle|yst[äa]v[äa]lle|kaverille)(?:ni)?|"
        + "mutter|vater|bruder|schwester|frau|mann|chef|chefin|freund|freundin)$")
    private static let notAName: Set<String> = ["me", "us", "it", "this", "that", "these", "those", "him",
        "her", "them", "you", "everyone", "everybody", "someone", "somebody", "anyone", "a", "an", "the", "to", "for", "from", "of",
        "in", "on", "with", "about", "and", "or", "is", "not", "back", "again", "out", "size", "mode", "file", "files", "box", "field", "editor",
        "message", "messages", "text", "sms", "tone", "history", "received", "sent", "color", "colour", "style", "format", "recognition",
        "summary", "translation", "adventure", "queue", "generation", "generator", "analysis",
        "input", "output", "team", "group", "channel", "room", "slack", "whatsapp", "telegram", "signal", "email", "mail", "gmail",
        "instagram", "linkedin", "facebook", "twitter", "discord", "teams", "christmas", "easter", "work", "school", "home",
        "customers", "clients", "users", "members", "guests", "employees", "staff", "colleagues", "friends", "students", "people",
        "minulle", "mulle", "meille", "sille", "hänelle", "sinulle", "teille", "heille", "kaikille", "tiimille", "ryhmälle", "asiakkaille",
        "mir", "uns", "ihm", "ihr", "ihnen", "alle", "kunden", "kollegen", "der", "die", "das", "den", "dem",
        "mal", "doch", "noch", "jetzt", "gern", "gerne", "schnell", "kurz", "einfach", "auch", "nur", "bitte", "dann", "später", "heute", "morgen",
        "wieder", "lieber", "eigentlich", "vielleicht", "gleich", "sofort", "automatisch", "selbst", "zuerst", "erstmal", "eltern", "lehrer", "mitarbeiter", "nachbarn", "gäste", "schüler", "äänettömälle", "überhaupt", "damit", "wie", "dir", "dich", "mich", "euch", "jemandem", "allen", "denen",
        "just", "only", "as", "via", "off", "over", "along", "all", "both", "also", "now", "tomorrow", "myself", "yourself",
        "niille", "hälle", "muille", "itselle", "itselleni", "jollekulle"]
    /// After a name these begin what to write, also in capitals: "Text Mum Happy Birthday".
    private static let textWord: Set<String> = ["merry", "happy", "good", "ok", "okay", "yes", "yep", "no", "thanks",
        "thank", "hello", "hi", "hey", "love", "sorry", "congratulations", "congrats", "welcome", "see", "i", "i'm", "i’m", "we", "are",
        "where", "when", "what", "how", "why", "call", "come", "running", "late", "later", "today", "tonight", "tomorrow", "hyvää", "hyvät", "onnea",
        "kiitos", "hei", "moi", "frohe", "alles", "hallo", "danke"]

    private static func has(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }
    private static func cut(_ r: NSRegularExpression, _ s: String) -> String {
        r.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "")
    }

    /// Who the message is for when the request says nothing about its text; nil for everything else, and for what is not clear.
    static func bareTo(_ raw: String) -> String? { bareTo(raw, byMail: false) }

    private static func bareTo(_ raw: String, byMail: Bool) -> String? {
        let all = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if all.isEmpty || all.contains("\n") || all.count > 80 || all.hasSuffix("?") && !has(asking, all) { return nil }
        var t = cut(rx("[\\s.!?…]+$"), all).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        t = cut(lead, t)
        while has(tail, t) { t = cut(tail, t) }
        for order in orders {
            guard let m = order.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), let r = Range(m.range(at: 1), in: t) else { continue }
            let who = cut(mine, String(t[r])).trimmingCharacters(in: .whitespaces)
            return byMail && has(address, who) || isRecipient(who, loose: has(loose, t)) ? who : nil
        }
        return nil
    }

    private static let mine = rx("^(?:my|the|mun|minun|mein(?:e[rmn]?)?)\\s+")

    /// One name, or two that are both plainly people: "Margit and Tom", "mum and dad".
    private static func isRecipient(_ who: String, loose: Bool) -> Bool {
        guard let m = rx(" (?:and|und|ja) ").firstMatch(in: who, range: NSRange(who.startIndex..., in: who)), let r = Range(m.range, in: who) else {
            return isName(who, loose: loose)
        }
        let first = String(who[..<r.lowerBound]), second = String(who[r.upperBound...])
        return isName(cut(mine, first), loose: true) && isName(cut(mine, second), loose: true)
            && !textWord.contains(second.split(separator: " ")[0].lowercased())
    }

    /// One word, or several that all begin with a capital letter: "Tom hello there" already says what to write.
    private static func isName(_ who: String, loose: Bool) -> Bool {
        if has(rx("^\\+?[0-9][0-9 ()./-]{2,}$"), who) || has(people, who) { return true }
        guard has(rx("^[\\p{L}\\p{M}'’. -]+$"), who) else { return false }
        let words = who.split(separator: " ")
        if words.count > 4 || words.contains(where: { notAName.contains($0.lowercased()) }) { return false }
        if words.dropFirst().contains(where: { textWord.contains($0.lowercased()) }) { return false }
        return words.count == 1 && !loose || words.allSatisfy { $0.first?.isUppercase == true }
    }

    /// Words between the verb and "email" that make it a text message about mail, or somebody's address.
    private static let mail = "(?:e-?)?mail", gap = "(?:(?!(?:(?:my|meine?|\\S+['’]s) \(mail)|message|text|sms|about|that|if|whether|nachricht|dass|i|we|(?:got|check)(?= (?:your|my|the|his|her|our) )|deine?)\\b)\\S+ )"
    private static let email = rx("^(?:"
        + "(?:(?:send|write|compose|draft|shoot) \(gap){0,4}?|(?:make|create) (?:an? )?(?:(?:new|quick|short) )?)?\(mail)e?\\b(?![\\s-]+(?:address|app\\b|came\\b|is\\b|from\\b))"
        + "|(?:\(fiSend) (?:(?!viesti|tekstari|ett[äa] )\\S+ ){0,2}?(?:s[äa]hk[öo]posti|meili)(?!osoi)|meilaa\\b)"
        + "|(?:schicke?|sende|schreibe?) \(gap){0,3}?\(mail)\\b(?![\\s-]*adress|[\\s-]+ist\\b)"
        + "|\(gap){1,4}?\(mail) (?:an \\S+ )?(?:schicken|senden|schreiben)\\b)")
    /// "Email Anna that ...": a mail, not a text message.
    static func asksEmail(_ request: String) -> Bool { has(email, cut(lead, request.trimmingCharacters(in: .whitespacesAndNewlines))) }

    private static let mailWord = rx("(?<!\\S)\(mail)e?(?=[.,:;!?…]*(?:\\s|$))"), deMailWord = rx("(?<=eine? )\(mail)(?=[.,:;!?…]*(?:\\s|$))")
    private static let fiMailWord = rx("(?<!\\S)(?:s[äa]hk[öo]posti(?:viesti)?|meili)(?=(?:n|[äa])?[.,:;!?…]*(?:\\s|$))")
    /// "E-Mail an Anna", with or without a verb after it.
    private static let mailAn = rx("^((?:bitte,? )?)message an (.+?)(?: (?:schicken|senden|schreiben))?[\\s.!]*$")
    /// "Email Template", "Mail Server": a thing named after mail, not a person. "Write an email to Marketing" is still one to them.
    private static let mailThing = rx("^\(mail) (?:marketing|newsletters?|templates?|signatures?|subject|etiquette|address(?:es)?|campaigns?|app|client|accounts?|"
        + "notifications?|settings?|setup|inbox|search|attachments?|domain|server|provider|list|format|login|password|drafts?|spam|filters?|thread|verification"
        + "|vorlagen?|adressen?|signatur(?:en)?|passw[öo]rt(?:er)?|kont(?:o|en)|betreff|postfach|anh[äa]nge?|einstellungen|programme?|anbieter|verteiler|listen?|ordner"
        + "|entw[üu]rfe?|benachrichtigung(?:en)?|kampagnen?|absender|empf[äa]nger|suche|zugang|anmeldung|verlauf|werbung)(?!\\p{L})")

    private static func first(_ r: NSRegularExpression, _ s: String, _ template: String) -> String? {
        guard let m = r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return r.stringByReplacingMatches(in: s, range: m.range, withTemplate: template)
    }
    /// The same line about a message: its first mail word becomes the message word of that language. "anna@mail.com" stays as it is.
    private static func asMessage(_ s: String) -> String {
        first(deMailWord, s, "nachricht") ?? first(fiMailWord, s, "viesti") ?? first(mailWord, s, "message") ?? s
    }

    /// "Email Anna", without what to write: who the mail is for, by the rules of `bareTo`; also an address.
    static func bareEmail(_ raw: String) -> String? {
        let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard asksEmail(line), !has(mailThing, cut(lead, line)) else { return nil }
        let message = asMessage(line)
        return bareTo(first(mailAn, message, "$1schreibe eine nachricht an $2") ?? message, byMail: true)
    }

    /// The answer while a mail's text is asked for, for `cancelled`, `otherOrder` and `text`: "cancel the email" and "email her that ..."
    /// are read as said of a message. In "write her thanks for the email" the mail word is the user's own text and stays.
    static func mailAnswer(_ heard: String, to: String = "") -> String {
        let m = asMessage(heard)
        if cancelled(m) || asksEmail(heard) && otherOrder(m, to: to) { return m }
        let line = cut(um, m.trimmingCharacters(in: .whitespacesAndNewlines)), text = cut(instruction(to), line)
        return asksEmail(heard) && text != line && heard.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(text) ? m : heard
    }

    /// One clean address: not "a@b.com;", "<a@b.com>" or two with a comma.
    private static let address = rx("^[^\\s@,;:<>()\"“”]+@[^\\s@,;:<>()\"“”?/]+\\.[\\p{L}\\d-]{2,}$")
    static func isAddress(_ to: String) -> Bool { has(rx("^\\S+@\\S+\\.\\S+$"), to) }

    /// A mail draft with this text. The receiver only when `to` is an address: a name is for the user to pick.
    static func mailURL(to: String, text: String) -> URL? {
        let plain = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let body = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: "\r\n")
        guard let to = (isAddress(to) ? to : "").addingPercentEncoding(withAllowedCharacters: plain.union(CharacterSet(charactersIn: "@"))),
              let body = body.addingPercentEncoding(withAllowedCharacters: plain) else { return nil }
        return URL(string: "mailto:\(to)?body=\(body)")
    }

    /// Only a whole line that calls it off. "Oh no!" and "Please don't" can be what to write.
    private static let no = rx("^(?:actually[\\s,]+)?i changed my mind[\\s.!]*$|^(?!oh,? no[\\s.!]*$)(?:(?:actually|oh|no|nope|ok|okay|well|wait|um+|uh+|ei|nein|cancel|never ?mind"
        + "|(?:please|sorry|nah|ah|hmm+|just|yes|yeah)(?=[\\s,.]+(?:(?:please|sorry|just|oh|no|ok|okay|actually|well|wait)[\\s,.]+)*(?:cancel|forget|never|do(?:n['’]?t| not) (?:send|write|text|message))))[\\s,.]+)*"
        + "(?:no|nope|no wait|no thank(?:s| you)|nothing|no message|never ?mind|forget (?:it|that|about (?:it|that))|stop(?: it)?|don['’]?t"
        + "|(?:cancel|stop|forget)(?: (?:it|that|this|(?:(?:the|this|that|my) )?\(thing)(?: to (?:my |the )?\\S+)?))?"
        + "|(?:don['’]?t|do not) (?:text|message) (?:her|him|them)|(?:don['’]?t|do not) (?:send|write)(?: (?:her|him|them))?(?: (?:it|that|this|anything|(?:(?:an?|the|this|that|any) )?\(thing)))?"
        + "|(?:peru|peruuta|unohda)(?: (?:se|viesti|koko juttu))?|antaa olla|ei(?: mit[äa][äa]n| kiitos| sittenk[äa][äa]n)?"
        + "|[äa]l[äa] (?:l[äa]het[äa]|kirjoita)(?: (?:sit[äa]|mit[äa][äa]n|viesti[äa]))?"
        + "|nein(?: danke)?|nichts|abbrechen|vergiss es|doch nicht(?: senden)?|stopp|keine nachricht|lass es|nicht (?:senden|schicken|schreiben))"
        + "(?:[\\s,]+(?:please|thanks|thank you|then|kiitos|danke|bitte))*[\\s.!]*$")
    static func cancelled(_ heard: String) -> Bool { has(no, heard.trimmingCharacters(in: .whitespacesAndNewlines)) }

    private static let otherLead = "^(?:(?:please|ok|okay|hey|qwen|no|actually|um+|uh+|bitte)[,\\s]+)*"
    /// Timers, alarms, reminders and searches; and as a whole line only, a few things the phone does.
    private static let other = rx("\(otherLead)(?:"
        + "(?!put (?:the|my|an?|this|that) (?:timer|alarm)(?: clock)?(?: back)? in (?:the|my|an?) (?!morning|evening|afternoon|calendar))"
        + "(?:set|start|put|cancel|stop) (?:(?!(?:his|her|their|our|because|when|if|and|off|car|house|burglar|fire|smoke)\\b)[\\p{L}\\d:.-]+ ){0,5}(?:timer|alarm)s?\\b(?!,? (?:when|before|after|if|because|so|off|went|is|was|company|contract|system)\\b)"
        + "|(?:set|make|create|cancel) (?:an? |the |my |another )?reminder\\b|remind me (?:to|about|at|in)\\b|wake me(?: up)? (?:at|in)\\b"
        + "|(?:laita|aseta|k[äa]ynnist[äa]|pist[äa]|peru|peruuta|pys[äa]yt[äa]) (?:(?!ja )[\\p{L}\\d]+ ){0,2}(?:ajasti|her[äa]tys|h[äa]lytys|muistutus)"
        + "|(?:muistuta (?:minua|mua)|her[äa]t[äa] (?:minut|mut))(?!\\p{L}| kun )"
        + "|(?:stelle?|setze?|starte?|stoppe?|l[öo]sche?) (?:(?!dein|und )[\\p{L}\\d-]+ ){0,4}(?:[\\p{L}\\d-]+-)?(?:timer|wecker)\\b(?!,? (?:when|before|after|if|because|so|off|went|is|was|wenn|bevor)\\b)"
        + "|(?:erinnere?|wecke?) mich\\b(?!,? wenn\\b)"
        + "|search (?:(?:in |on )?(?:my |the )?(?:web|internet|net|google|gmail|e-?mails?|mail|inbox|calendar|drive|slack|outlook|notes|files) for|for(?! (?:my|our|it|them|me|him|her)\\b)) \\S"
        + "|google (?!(?:it|that|this|says?|said|is|was|has|maps?|docs?|drive|calendar|meet|photos|pay|play|translate|wants?|gave|sent|made|got|has|just|will|can|did|lost|found|told|took|knows?|thinks|suggests|keeps|does|doesn['’]t|isn['’]t|shows (?:the|it|us|me|that)|\\p{L}+ed"
        + "|(?:chrome|home|pixel|flights|assistant|sheets?|forms?|ads|search|earth|news) (?:is|are|was|isn['’]t|has|keeps|won['’]t|doesn['’]t|says|crashed|stopped))\\b)\\S"
        + "|etsi (?:netist[äa]|googlesta|gmailista) \\S|googlaa (?!se\\b)\\S|suche? (?:im (?:internet|web|netz)|bei google|in gmail) nach \\S)"
        + "|^(?:(?:please|hey|qwen)[,\\s]+)*(?:take a screenshot|(?:turn|switch) (?:(?:on|off) (?:the )?(?:flashlight|torch)|(?:the )?(?:flashlight|torch) (?:on|off))"
        + "|(?<!please[ ,]{1,2})go home(?! please)|what time is it(?: now)?|what(?:['’]s| is) the time"
        + "|ota kuvakaappaus|(?:laita|sytyt[äa]|sammuta) taskulamppu(?: p[äa][äa]lle| pois(?: p[äa][äa]lt[äa])?)?|(?:paljonko|mit[äa]) kello on"
        + "|mache? einen screenshot|(?:(?:mache?|schalte?) die )?taschenlampe (?:an|aus|ein)|wie sp[äa]t ist es|wie viel uhr ist es)(?:,? (?:please|kiitos|bitte))?[\\s.!?]*$")
    /// "Remind me to bring your keys" is said to a person. German and Finnish words only after their own verbs: "sun" is English too.
    private static let toThem = rx("(?<!thank )\\byou(?:r|rs)?\\b"
        + "|\\b(?:erinnere?|wecke?|stelle?|setze?|starte?|stoppe?|l[öo]sche?) (?:.*[ ,])?(?<!danke )(?:du|dir|dich|dein(?:e[mnrs]?)?|wenn wir)\\b"
        + "|\\b(?:(?:erinnere?|wecke?) mich|stelle? (?:bitte )?(?:den|die) \\S+(?: bitte)?) nicht\\b"
        + "|\\b(?:muistuta|her[äa]t[äa]|laita|aseta|k[äa]ynnist[äa]|pist[äa]|peru|peruuta|pys[äa]yt[äa]) (?:.*[ ,])?(?<!kiitos )(?:sun|sut|sulle|sinun|sinut|sinulle|sinua)\\b"
        + "|\\b(?:muistuta|her[äa]t[äa]|laita) .* ettet(?:te)?(?!\\p{L})|\\b(?:muistuta|her[äa]t[äa]|laita) .* (?:kun|kuin) (?:(?:s[äa]|sin[äa]|me|te) )?\\p{L}+(?:t|[äa][äa]n)(?!\\p{L})")
    /// A message order that says its text; "send Tom a message when you land" does not.
    private static let otherMessage = rx("\(otherLead)(?:"
        + "(?:send|write) (?:(?:an? )?\(kind) to (?!(?:me|us|her|him|them)\\b)\\S+|(?!(?:me|us|her|him|them) )\\S+ an? \(kind))[:,]? (?!(?:when|if|before|after|once|as|too)\\b)\\S"
        + "|\(fiSend) (?:\(fiThing) (?!minulle|mulle|h[äa]nelle)\\S+lle|(?!minulle|mulle|h[äa]nelle)\\S+lle \(fiThing)),? ett[äa] "
        + "|(?:schicke?|sende|schreibe?) (?:\(deThing) an (?!mich|uns|sie|ihn)\\S+|(?!mir|uns|ihr|ihm|ihnen)\\S+ \(deThing)),? dass )")

    /// A new order for the app instead of the text. "Remember to buy milk" is the text. With who the message is for, "send a
    /// message to Margit that I'm late" is no other order while Margit's text is asked for.
    static func otherOrder(_ heard: String, to: String = "") -> Bool {
        let t = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        return has(other, t) && !has(toThem, t) || has(otherMessage, t) && !has(instruction(to), t)
    }

    /// "Um" also begins German ("Um sieben bin ich da", "Um ehrlich zu sein"), so it goes only before a comma, a full stop or an English word.
    private static let um = rx("^(?:(?:um+(?=[,.…]|\\s+(?:um+|uh+|i|tell|say|write|text|send|let|the|this|that|it|yes|yeah|yep|no|nope|not|ok|okay|sure|can|could|would|do|don|are|is|we|you|your|she|he|they|there|my"
        + "|please|just|sorry|hi|hello|hey|thanks|thank|what|when|where|why|how|if|maybe|actually|happy|merry|good|great|two|five|ten|fifteen|twenty|thirty|see|call|come|today|tomorrow|and|but|well|never)(?!\\p{L}))|uh+(?!\\s+(?:oh|huh)(?!\\p{L})))[,.…\\s]+)+(?=\\S)")

    /// "Say that again", "write that letter": not the text after "that".
    private static let thatNot = "(?:(?:down|again|out|is|was|once|slowly|first|later)\\b|(?:number|name|address|one|code) down\\b|(?:in|to) (?:my |his |her )?\\S+(?:,? please)?[\\s.!?]*$|please[\\s.!?]*$"
        + "|(?:e-?mail|mail|letter|list|report|text|note)\\b(?!(?: \\S+)? (?:is|are|was|has|had|will|would|can|came|comes|arrived|works|went|got)\\b))"
    /// After "write", what the app or the person is to write, not the text itself: "write her a nice message", "write it down".
    private static let writeNot = " (?:it|this)(?:[\\s.!?]*$| (?:down|in|again|for|to|on|out|up|with|as|now|by|like|please|properly|nicely|yourself|today|tomorrow|when|if|before|after)(?!\\p{L}))"
        + "| (?:more|often|clearly|neatly|slowly|something|anything|another|both)(?!\\p{L})| (?:now|today|tomorrow|please|first)[\\s.!?]*$| in (?:pen|pencil|capitals)(?!\\p{L})| (?:their|these|those|[^\\s'’]+['’]s) (?:\\S+ ){0,2}down(?!\\p{L})"
            + "| that (?!(?:is|was) )| (?:her|him|them)(?![\\p{L}'’:,])"
        + "| (?:my|his|our) (?:names?|numbers?|address|cv|essay|report|paper|speech|homework|story|notes?|list|letter|book|song|poem)(?!\\p{L}| (?:is|are|was|has|will)\\b)"
        + "| some (?:code|text|notes?|lines|words|poetry|music|more|letters|e-?mails)(?!\\p{L})| everything(?! (?:is|was|went|will|works|worked)\\b)(?!\\p{L})"
        + "| (?:my )?(?!(?:got|have|had|need|want|is|was|send|buy|bring|get|there|i) )[^\\s'’]+ an? (?:\\S+ ){0,4}?(?:message|text|sms|letter|note|card|poem|e-?mail|reply|apology|story|song|invitation)(?!\\p{L})"

    /// What stands in front of the text itself: "tell her that", "write to Margit:", "say". Never where the rest would be broken.
    private static func instruction(_ to: String) -> NSRegularExpression {
        let to = NSRegularExpression.escapedPattern(for: to.trimmingCharacters(in: .whitespacesAndNewlines))
        let name = to.isEmpty ? "" : "|(?:my |the )?" + to
        let who = "(?:her|him|them\(name))", fi = "(?:h[äa]nelle|h[äa]lle|sille|niille|heille\(name)" + (to.isEmpty ? "" : "|\(to)\\p{L}{0,3}lle") + ")"
        let then = "(?! +(?:(?:back|again|too|now|later|soon|first|today|tonight|tomorrow|please|yourself|everything|instead|already)(?:,? (?:please|now))?|(?:the|my|your) \\p{L}+)[\\s.!?]*$|(?<=her) +(?:mother|mum|mom|father|dad|parents|brother|sister|son|daughter|husband|wife|boyfriend|girlfriend|friends?|boss|teacher|name|number|address)(?!\\p{L}| (?:is|are|was|has|will|says|said|called)\\b))(?:,? that[:,]? +|[:,]? +(?!(?:that|to|not to|about|if|whether|when|how|what|where|why|who|back|again|too|down|an?) ))(?=\\S)"
        let not = writeNot + (name.isEmpty ? "" : "| (?:\(name.dropFirst()))(?: an? |,? (?:back|again|now|later|soon|today|tomorrow|please)[\\s.!?]*$)")
        return rx("^(?:(?:(?:please|ok|okay|just|can you|could you|(?:yes|yeah|hey)(?=[,\\s]+(?:(?:please|just)[,\\s]+)?tell ))[,\\s]+)*(?:"
            + "(?:(?:tell|text|message|write) \(who)|(?:say|write) to \(who)|let \(who) know"
            + "|(?:send|write) (?:(?:an? |the )?\(thing) to \(who)|\(who) an? \(thing))(?: saying)?)\(then)"
            + "|(?:say|write) that +(?!\(thatNot))(?=\\S))"
            + "|(?:(?:ok|okay|just)[,\\s]+)*(?:say(?!:? (?:if|whether|to) | that (?!(?:is|was) )| it (?:again|in|out|loud|louder|with|to|like|once|now|slowly|properly)(?!\\p{L})| (?:when|it|no more)[\\s.!?]*$| (?:something|anything|the word)(?!\\p{L})| (?:what|where|who|how) (?:you|he|she|they) )|write(?!\(not)|:? (?:me|us|to|back|soon|down|about|your|the|an?|when|if|whether|before|as)(?!\\p{L})))[:,]? +(?=\\S)"
            + "|please[,\\s]+(?:say|write)[:,]? +(?=(?:i|we)(?:['’]\\p{L}+)? )"
            + "|(?:(?:sano|kerro|kirjoita|laita)(?: \(fi))?,? (?:ett[äa]|et(?= ))|sano \(fi)(?!,? (?:kun|jos|ett[äa]|ette[in]|ettet|huomenna|suoraan|jotain|heti|itse)(?!\\p{L})))[:,]? +(?=\\S)"
            + "|(?:sano|kirjoita): +(?=\\S)|kirjoita,? +(?!.* (?:kort(?:tiin|teihin)|oveen|lappuun|listaan))(?=(?:hyv[äa][äa]|onnea|olen|oon|tulen)(?!\\p{L}))"
            + "|(?:sage?|schreibe?)(?: einfach)?(?:: +(?=\\S)|,? +(?=(?:ich(?! (?:doch|ja|mal|dir|euch|ihr|ihm|ihnen|auch|nicht|nichts|nur|später|gleich|morgen|heute|noch|gerne?|so|immer|lieber|besser|auf|es|das|dem|den|allen)\\b)|wir|alles gute|frohe[sn]?)(?!\\p{L})))"
            + "|(?:sage?|schreibe?) (?:ihr|ihm|ihnen\(name))[:,]? +(?=(?:ich|wir) ))")
    }

    /// The answer to "What should I write to Margit?": "say I'm late" and "tell Margit I'm late" are the text "I'm late".
    static func text(_ heard: String, to: String = "") -> String {
        let t = cut(instruction(to), cut(um, heard.trimmingCharacters(in: .whitespacesAndNewlines)))
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}
