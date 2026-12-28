import XCTest
@testable import AgentCore

/// The same lines as the Android app's MessageCoreTest.
final class MessageCoreTests: XCTestCase {
    func testWhoItIsFor() {
        let lines: [(String, String?)] = [
            ("Send a message to Margit", "Margit"),
            ("send a message to margit", "margit"),
            ("Can you send a text to Margit?", "Margit"),
            ("Send Margit a message", "Margit"),
            ("send my brother a text", "brother"),
            ("Text Margit", "Margit"),
            ("message mum please", "mum"),
            ("Write a message to Anna Virtanen.", "Anna Virtanen"),
            ("send a text message to +358 40 123 4567", "+358 40 123 4567"),
            ("L\u{00e4}het\u{00e4} viesti Margitille", "Margitille"),
            ("laita Margitille viesti", "Margitille"),
            ("Schick Anna eine Nachricht", "Anna"),
            ("Schreib bitte eine Nachricht an Anna", "Anna"),
            ("Send a message to Margit that I'm late", nil),
            ("Text Tom hello there", nil),
            ("Message Tom: hi", nil),
            ("Text Margit I'm ten minutes late", nil),
            ("Send a message to the team", nil),
            ("send a message to margit on whatsapp", nil),
            ("Send a message", nil),
            ("Send me a message", nil),
            ("text size", nil),
            ("Text me", nil),
            ("Message received", nil),
            ("Write a message to my boss about the holiday", nil),
            ("Write a text about Helsinki", nil),
            ("Who can send a message to Margit?", nil),
            ("Text Margit?", nil),
            ("Call Margit", nil),
            ("Send the message to Margit again", nil),
            ("", nil),
        ]
        for (said, who) in lines { XCTAssertEqual(MessageCore.bareTo(said), who, said) }
    }
    func testAnswers() {
        for no in ["cancel", "Never mind.", "no", "Nothing", "peru", "nein", "don't send it"] { XCTAssertTrue(MessageCore.cancelled(no), no) }
        for yes in ["No problem, see you at five", "I'm late", "Stop at the shop please", "Nothing new here"] { XCTAssertFalse(MessageCore.cancelled(yes), yes) }
        for o in ["set a timer for five minutes", "Set an alarm for seven", "OK, cancel the timer"] { XCTAssertTrue(MessageCore.otherOrder(o), o) }
        for o in ["Remember to buy milk", "I set off now", "The alarm went off"] { XCTAssertFalse(MessageCore.otherOrder(o), o) }
        let texts = [("say I'm late", "I'm late"), ("tell her that i'm late", "I'm late"), ("I'm ten minutes late", "I'm ten minutes late"), ("Write to her: merry christmas", "Merry christmas"), ("Say hello to grandma", "Hello to grandma"), ("tell me when you land", "Tell me when you land")]
        for (heard, text) in texts { XCTAssertEqual(MessageCore.text(heard), text) }
    }
    func testEmail() {
        for m in ["Email Anna that the meeting is moved", "send an email to Tom", "Please write Anna an e-mail"] { XCTAssertTrue(MessageCore.asksEmail(m), m) }
        for m in ["Text Anna that the email came", "Send Tom my email address", "Send a message to Anna"] { XCTAssertFalse(MessageCore.asksEmail(m), m) }
    }
    /// "Email Anna" without a text: the app asks what to write. The same lines as the Android app's MessageCoreTest.
    func testWhoTheMailIsFor() {
        let lines: [(String, String?)] = [
            ("Email TestPerson", "TestPerson"),
            ("email Anna", "Anna"),
            ("Email Anna Virtanen.", "Anna Virtanen"),
            ("send an email to Tom", "Tom"),
            ("Send Tom an email", "Tom"),
            ("Can you send Tom an e-mail?", "Tom"),
            ("Please email Anna", "Anna"),
            ("Email my boss", "boss"),
            ("Mail Anna", "Anna"),
            ("Email anna@example.com", "anna@example.com"),
            ("Send an email to tom.smith@mail.com please", "tom.smith@mail.com"),
            ("Send an email to mail@email.com.", "mail@email.com"),
            ("Schreib Anna eine E-Mail", "Anna"),
            ("Schick eine Mail an Anna", "Anna"),
            ("E-Mail an Anna", "Anna"),
            ("lähetä sähköposti Annalle", "Annalle"),
            ("Voitko lähettää Annalle sähköpostin?", "Annalle"),
            ("Email Anna that I am late", nil),
            ("Email Anna I am late", nil),
            ("Email anna@example.com that I am late", nil),
            ("Send Tom an email about the party", nil),
            ("Schreib Anna eine E-Mail, dass ich später komme", nil),
            ("lähetä sähköposti Annalle että olen myöhässä", nil),
            ("search my email for the flight", nil),
            ("did Anna email me?", nil),
            ("Did you email Anna?", nil),
            ("Email Anna?", nil),
            ("email is down", nil),
            ("email settings", nil),
            ("write an email", nil),
            ("write an email about the party", nil),
            ("read my emails from Tom", nil),
            ("Email from Tom", nil),
            ("Email address of Anna", nil),
            ("Send Tom my email", nil),
            ("Email me", nil),
            ("Text Anna", nil),
            ("Send a message to anna@example.com", nil),
            ("Call Anna", nil),
            ("", nil),
        ]
        for (said, who) in lines { XCTAssertEqual(MessageCore.bareEmail(said), who, said) }
        for said in ["Email Anna", "send an email to Tom", "Send Tom an email", "Email anna@example.com", "Text anna@example.com"] { XCTAssertNil(MessageCore.bareTo(said), said) }
    }
    func testMailCalledOff() {
        for no in ["cancel", "Never mind.", "cancel the email", "No email", "don't send the mail", "Don't email her", "peruuta sähköposti"] { XCTAssertTrue(MessageCore.cancelled(MessageCore.mailAnswer(no)), no) }
        for yes in ["I'm late", "The email came", "No email came today"] { XCTAssertFalse(MessageCore.cancelled(MessageCore.mailAnswer(yes)), yes) }
        XCTAssertFalse(MessageCore.cancelled("cancel the email"), "only while a mail is asked for")
    }
    /// One line per check, "what [who the message is for]: line => result". The same table is in the Android app's MessageCoreTest.
    private static let table = """
        to: Send a message to Margit => Margit
        to: send a message to margit => margit
        to: Can you send Margit a text? => Margit
        to: Text Mary Ann Smith => Mary Ann Smith
        to: message mum please => mum
        to: text my best friend => best friend
        to: Write a message to my boss => boss
        to: um send a message to margit => margit
        to: shoot margit a text => margit
        to: I would like to send a message to Margit => Margit
        to: Let me text Margit => Margit
        to: I need you to message Tom now => Tom
        to: Send a message to Margit and Tom => Margit and Tom
        to: text mum and dad => mum and dad
        to: Text Margit, thanks => Margit
        to: Send another message to Tom => Tom
        to: Lähetä tekstari Margitille => Margitille
        to: Voitko lähettää viestin Margitille? => Margitille
        to: laita margitille viestiä => margitille
        to: lähetä viesti mun vaimolle => vaimolle
        to: Lähetä viesti Margitille ja Tomille => Margitille ja Tomille
        to: laita viesti Margitille kiitos => Margitille
        to: Haluaisin lähettää viestin Margitille => Margitille
        to: Kannst du Anna eine Nachricht schicken? => Anna
        to: Kannst du bitte eine Nachricht an Anna schicken? => Anna
        to: schick eine nachricht an meine mutter => mutter
        to: Schreib meiner Frau eine Nachricht => Frau
        to: Write a message for Christmas => -
        to: Write a short message for Mother's Day => -
        to: Write a text for Instagram => -
        to: Write a text to Instagram => -
        to: write a text for school => -
        to: Compose a message for Easter => -
        to: Write a message to customers => -
        to: send a message to customers => -
        to: text adventure => -
        to: Text summary => -
        to: text translation => -
        to: message queue => -
        to: Text Margit Merry Christmas => -
        to: Text Mum Happy Birthday => -
        to: Send a message to Margit Merry Christmas => -
        to: Text Tom OK => -
        to: Message Tom Thanks => -
        to: Message Tom Running Late => -
        to: text tom hello => -
        to: Send a message to Tom tomorrow => -
        to: Text Tom and ask him to call => -
        to: Text Tom and Call Me => -
        to: Send the message to Margit => -
        to: Send her a message => -
        to: Send out a message => -
        to: Can I text Margit? => -
        to: Lähetä viesti Margitille että olen myöhässä => -
        to: kirjoita viesti asiakkaille => -
        to: Laita mulle viesti => -
        to: Schreib eine Nachricht an Kunden => -
        to: Schick Anna eine Nachricht, dass ich spät komme => -
        to: Schick mir eine Nachricht => -
        cancel: No, never mind => yes
        cancel: no thanks => yes
        cancel: No thank you. => yes
        cancel: Never mind, thanks => yes
        cancel: actually never mind => yes
        cancel: never mind then => yes
        cancel: Forget about it => yes
        cancel: Cancel the message => yes
        cancel: cancel that please => yes
        cancel: Please cancel => yes
        cancel: OK, cancel => yes
        cancel: Don't send a message => yes
        cancel: do not send anything => yes
        cancel: don't write anything => yes
        cancel: please don't send it => yes
        cancel: Stop it => yes
        cancel: stop please => yes
        cancel: no wait => yes
        cancel: Ei kiitos => yes
        cancel: Peruuta viesti => yes
        cancel: peru se => yes
        cancel: Älä lähetä => yes
        cancel: ei sittenkään => yes
        cancel: Nein danke => yes
        cancel: Vergiss es. => yes
        cancel: doch nicht => yes
        cancel: lass es => yes
        cancel: No I can't come => no
        cancel: No, I am at home => no
        cancel: Oh no! => no
        cancel: Sorry, no => no
        cancel: Please don't => no
        cancel: OK thanks => no
        cancel: Stop by at six => no
        cancel: Cancel the dinner => no
        cancel: Forget the milk => no
        cancel: Don't send the kids yet => no
        cancel: No message from Tom yet => no
        cancel: Never mind the rain, we are coming => no
        cancel: Ei kiirettä => no
        cancel: Ei mitään uutta => no
        cancel: Nichts Neues hier => no
        cancel: Lass es dir schmecken => no
        order: set a 5-minute timer => yes
        order: Set the alarm for 7:30 => yes
        order: No, set a timer for ten minutes => yes
        order: Cancel my alarm => yes
        order: stop the timer => yes
        order: Set a timer for five minutes, thank you => yes
        order: Set a reminder for six => yes
        order: remind me to buy milk at five => yes
        order: Wake me up at seven => yes
        order: laita ajastin viiteen minuuttiin => yes
        order: Laita herätys seitsemäksi => yes
        order: Peruuta ajastin => yes
        order: muistuta minua maidosta kello viisi => yes
        order: Herätä minut seitsemältä => yes
        order: stell einen timer auf fünf minuten => yes
        order: Stell den Wecker auf sieben Uhr => yes
        order: Stelle einen 5-Minuten-Timer => yes
        order: erinnere mich an die Milch => yes
        order: Weck mich um sieben => yes
        order: Take a screenshot => yes
        order: Ota kuvakaappaus => yes
        order: turn on the flashlight => yes
        order: Turn the torch off => yes
        order: laita taskulamppu päälle => yes
        order: Mach die Taschenlampe an => yes
        order: go home => yes
        order: What time is it? => yes
        order: Paljonko kello on? => yes
        order: Wie spät ist es? => yes
        order: search gmail for my flight => yes
        order: Search the web for pizza => yes
        order: search for flights to Rome => yes
        order: google pizza near the station => yes
        order: Etsi netistä juna-aikataulut => yes
        order: Such im Internet nach Pizza => yes
        order: Send a message to Tom saying hi => yes
        order: Send Tom a message that I'm late => yes
        order: Lähetä viesti Tomille että olen myöhässä => yes
        order: Schick Tom eine Nachricht, dass ich spät komme => yes
        order [Margit]: Send a message to Tom saying hi => yes
        order [Margit]: Send a message to Margit that I'm late => no
        order [Margit]: Send her a message that I'm late => no
        order: Cancel dinner because the alarm went off => no
        order: Set the alarm when you leave => no
        order: Set your alarm for seven => no
        order: Put a reminder on the fridge => no
        order: Remind me to bring your keys => no
        order: Remind me when you are home => no
        order: Muistuta minua kun tulet => no
        order: Laita uuni ja ajastin päälle => no
        order: Stell deinen Wecker => no
        order: Take a screenshot of the ticket => no
        order: what time is it there => no
        order: Go home now, it is late => no
        order: Please go home => no
        order: Search the kitchen for my keys => no
        order: Search for my keys => no
        order: Google it => no
        order: Google Maps says twenty minutes => no
        order: Google offered me a job => no
        order: Send me a message when you land => no
        order: Send Tom a message when you land => no
        order: Send the invoice to Tom => no
        order: Write to her: merry christmas => no
        order: What's the weather in Berlin => no
        email: Email Anna that I'm late => yes
        email: send my boss an email that i am sick => yes
        email: write my mother an email about christmas => yes
        email: send a mail to anna that i'm late => yes
        email: mail anna that i'm late => yes
        email: create an email to Anna => yes
        email: Make a short email to anna => yes
        email: Shoot Tom an e-mail => yes
        email: um, email anna that i'm late => yes
        email: I need you to email anna => yes
        email: Can you draft an email to Tom? => yes
        email: Lähetä sähköposti Annalle että olen myöhässä => yes
        email: Voitko lähettää Annalle sähköpostin? => yes
        email: kirjoita meili Annalle => yes
        email: schick anna eine e-mail dass ich spät komme => yes
        email: Schreib eine Mail an Anna => yes
        email: Kannst du Anna eine E-Mail schicken? => yes
        email: send Margit Tom's email => no
        email: Send him my email => no
        email: Send Anna the email address => no
        email: Email address of Anna => no
        email: Mail came today => no
        email: Send Tom a text about email => no
        email: Send Tom a message that the mail came => no
        email: Text Anna, the email is down => no
        email: Make sure the mail is sent => no
        email: Laita viesti että sähköposti tuli => no
        email: Lähetä Tomille sähköpostiosoitteeni => no
        email: Lähetä viesti Annalle => no
        email: Schick Tom meine E-Mail-Adresse => no
        email: Schick Anna eine Nachricht => no
        email: Call Anna => no
        text [Margit]: tell margit i'm late => I'm late
        text [Margit]: Tell Margit that I'm late => I'm late
        text [Margit]: tell her that's fine => That's fine
        text [Margit]: please tell her i'm late => I'm late
        text [Margit]: text her i'm late => I'm late
        text [Margit]: write her that i'm late => I'm late
        text [Margit]: Let her know I'm late => I'm late
        text [Margit]: Write to Margit that I'm late => I'm late
        text [Margit]: Say to Margit that I'm late => I'm late
        text [Margit]: Say: happy birthday => Happy birthday
        text [Margit]: write merry christmas => Merry christmas
        text [Margit]: send a message to margit that i'm late => I'm late
        text [Margit]: send her a message saying i'm late => I'm late
        text [brother]: tell my brother i'm late => I'm late
        text [+358 40 123 4567]: tell him i'm late => I'm late
        text [Margit]: um say hi => Hi
        text [Margit]: Uh, I'm late => I'm late
        text [Margit]: Um sieben bin ich da => Um sieben bin ich da
        text [Margit]: sano hänelle että olen myöhässä => Olen myöhässä
        text [Margit]: Sano Margitille että olen myöhässä => Olen myöhässä
        text [Margit]: Sano kun olet perillä => Sano kun olet perillä
        text [Anna]: Sag ihr, ich komme später => Ich komme später
        text [Anna]: Sag ihr, dass ich spät bin => Sag ihr, dass ich spät bin
        text [Margit]: Write me when you land => Write me when you land
        text [Margit]: Write to me when you land => Write to me when you land
        text [Margit]: write back when you can => Write back when you can
        text [Margit]: Write when you land => Write when you land
        text [Margit]: Write the report by Friday => Write the report by Friday
        text [Margit]: Write that down => Write that down
        text [Margit]: Text me when you land => Text me when you land
        text [Margit]: Let me know when you land => Let me know when you land
        text [Margit]: Tell her to call me => Tell her to call me
        text [Margit]: Tell Tom I'm late => Tell Tom I'm late
        text [Margit]: Can you say hi to Tom => Can you say hi to Tom
        text [Margit]: Ok, see you at five => Ok, see you at five
        text [Margit]: Remember to buy milk => Remember to buy milk
        text: Say I'm late => I'm late
        text: Tell Margit I'm late => Tell Margit I'm late
        to: schick mal eine nachricht => -
        to: schick bitte eine nachricht => -
        to: schick noch eine nachricht => -
        to: schick doch eine SMS => -
        to: ich möchte gerne eine nachricht schicken => -
        to: kannst du mal eine nachricht schicken => -
        to: kannst du auch eine sms schicken? => -
        to: schick jemandem eine nachricht => -
        to: ich möchte dir eine nachricht schicken => -
        to: schick eine nachricht an mich => -
        to: send just a message => -
        to: send as a text => -
        to: send myself a message => -
        to: send over a message => -
        to: laita niille viesti => -
        to: laita hälle viesti => -
        to: Lähetä viesti itselleni => -
        to: schick anna mal eine nachricht => anna
        to: ich möchte gerne Anna eine Nachricht schicken => Anna
        to: Schick doch bitte Anna eine Nachricht => Anna
        to: lähetä viesti äidilleni => äidilleni
        to: lähetä viesti vaimolleni => vaimolleni
        to: Laita vaimolleni viesti kiitos => vaimolleni
        to: kirjoita viesti äidilleni => äidilleni
        to: i wanna send a message to tom => tom
        to: send a message to mum pls => mum
        cancel: sorry, cancel => yes
        cancel: sorry never mind => yes
        cancel: just cancel => yes
        cancel: just forget it => yes
        cancel: nah never mind => yes
        cancel: hmm never mind => yes
        cancel: yes cancel it => yes
        cancel: cancel cancel => yes
        cancel: never mind never mind => yes
        cancel: cancel the message to margit => yes
        cancel: forget the message => yes
        cancel: don't text her => yes
        cancel: don't send her a message => yes
        cancel: i changed my mind => yes
        cancel: stopp => yes
        cancel: doch nicht senden => yes
        cancel: keine nachricht => yes
        cancel: peru koko juttu => yes
        cancel: unohda koko juttu => yes
        cancel: antaa olla => yes
        cancel: Sorry, no thanks => no
        cancel: Sorry, ei => no
        cancel: Just don't => no
        cancel: Yes, no problem => no
        cancel: Yes, stop => no
        cancel: Let's cancel => no
        cancel: Let's forget it => no
        cancel: Sorry, I changed my mind => no
        cancel: Don't send her home yet => no
        cancel: Forget the message from Tom, call me => no
        cancel: Keine Nachricht von Tom => no
        cancel: Cancel the message plan => no
        order: weck mich bitte wenn du gehst => no
        order: weck mich nicht auf => no
        order: erinnere mich daran wenn wir uns sehen => no
        order: erinnere mich daran, dir das Buch zu geben => no
        order: erinnere mich an dein buch => no
        order: stell dir den wecker auf sechs => no
        order: muistuta mua palauttamaan sun takki => no
        order: muistuta minua antamaan sulle se kirja => no
        order: herätä minut huomenna kun lähdet töihin => no
        order: laita sun herätys seitsemäksi => no
        order: start the timer when i say go => no
        order: start a timer when they leave => no
        order: set the timer when the water boils => no
        order: starte den timer wenn das wasser kocht => no
        order: put the alarm clock in the bag => no
        order: put the timer back in the drawer => no
        order: cancel the alarm company contract => no
        order: google chrome is not working => no
        order: google home is broken => no
        order: remind me to buy sun cream => yes
        order: weck mich um sieben, danke dir => yes
        order: laita ajastin, kiitos sulle => yes
        order: muistuta minua soittamaan äidille kun pääsen kotiin => yes
        order: erinnere mich an das Buch => yes
        order: starte den timer => yes
        order: set the alarm clock for seven => yes
        order: set an alarm in the morning => yes
        order: google chrome extensions for tabs => yes
        order: google home insurance => yes
        text [Margit]: write her a nice message => Write her a nice message
        text [Margit]: write him a birthday message => Write him a birthday message
        text [Margit]: write margit a happy birthday message => Write margit a happy birthday message
        text [Margit]: write her an apology => Write her an apology
        text [Margit]: write mum a letter => Write mum a letter
        text [Margit]: write it down => Write it down
        text [Margit]: write my name on the list => Write my name on the list
        text [Margit]: write some code => Write some code
        text [Margit]: say that again => Say that again
        text [Margit]: say it in finnish => Say it in finnish
        text [Margit]: write that email today => Write that email today
        text [Margit]: write that letter please => Write that letter please
        text [Margit]: write this: i'm late => This: i'm late
        text [Margit]: write i'm a bit late => I'm a bit late
        text [Margit]: write have a nice day => Have a nice day
        text [Margit]: write my phone died => My phone died
        text [Margit]: write our flight is late => Our flight is late
        text [Margit]: write it's late => It's late
        text [Margit]: write it was great => It was great
        text [Margit]: write that the train is late => The train is late
        text [Margit]: write that the letter came => The letter came
        text [Margit]: say that i'm late => I'm late
        text [Margit]: say it was fun => It was fun
        text [Margit]: say that's fine => That's fine
        text [Anna]: Um ehrlich zu sein keine Lust => Um ehrlich zu sein keine Lust
        text [Anna]: Um Mitternacht => Um Mitternacht
        text [Anna]: Um was geht es? => Um was geht es?
        text [Anna]: Um sicher zu sein ruf an => Um sicher zu sein ruf an
        text [Anna]: Um dir zu helfen komme ich früher => Um dir zu helfen komme ich früher
        text [Anna]: Um mich musst du dir keine Sorgen machen => Um mich musst du dir keine Sorgen machen
        text [Anna]: Um eins => Um eins
        text [Anna]: Um diese Zeit => Um diese Zeit
        text [Margit]: um i'm late => I'm late
        text [Margit]: um, pizza at six? => Pizza at six?
        text [Margit]: Um the train is late => The train is late
        text [Margit]: um tell her i'm late => I'm late
        text [Margit]: sano sille että tulen kohta => Tulen kohta
        text [Margit]: sano hälle että tulen => Tulen
        text [Margit]: sano et oon myöhässä => Oon myöhässä
        text [Margit]: laita että olen myöhässä => Olen myöhässä
        text [Margit]: laita hänelle että olen myöhässä => Olen myöhässä
        text [Margit]: kirjoita: olen myöhässä => Olen myöhässä
        text [Margit]: kirjoita hyvää joulua => Hyvää joulua
        text [Margit]: sano: olen myöhässä => Olen myöhässä
        text [Margit]: sag ich komme später => Ich komme später
        text [Margit]: schreib: ich komme später => Ich komme später
        text [Margit]: schreib alles gute zum geburtstag => Alles gute zum geburtstag
        text [Margit]: please say i'm late => I'm late
        text [Margit]: yes tell her i'm late => I'm late
        text [Margit]: Sano, kun olet perillä => Sano, kun olet perillä
        text [Margit]: Kirjoita kun ehdit => Kirjoita kun ehdit
        text [Margit]: Laita uuni päälle => Laita uuni päälle
        text [Margit]: Laita ettei unohdu => Laita ettei unohdu
        text [Margit]: Sag ich doch => Sag ich doch
        text [Margit]: Schreib ich dir später => Schreib ich dir später
        text [Margit]: Please say hi to Tom => Please say hi to Tom
        text [Margit]: Please say something => Please say something
        text [Margit]: Yes, write to me => Yes, write to me
        text [Margit]: Hey, how are you => Hey, how are you
        email: write margit i got your email => no
        email: write margit i'll mail it tomorrow => no
        email: write to margit check your mail => no
        email: send tom i got the mail => no
        email: send tom check your mail => no
        email: schreib anna deine mail ist angekommen => no
        email: schreib anna die mail ist da => no
        email: ich will anna eine mail schicken => yes
        email: send anna the check by email => yes
        email: send anna a note by email => yes
        email: i wanna email anna => yes
        text [Margit]: Schreib ich morgen => Schreib ich morgen
        text [Margit]: Text him back => Text him back
        text [Margit]: Text him the code => Text him the code
        text [Margit]: Tell him later => Tell him later
        text [Margit]: Tell him the truth => Tell him the truth
        text [Margit]: Write Margit back => Write Margit back
        text [Margit]: Tell her mother I said hi => Tell her mother I said hi
        text [Margit]: Tell her mum is here => Mum is here
        text [Margit]: tell her the train is late => The train is late
        text [Margit]: Sano hänelle etten pääse tänään => Sano hänelle etten pääse tänään
        text [Margit]: Say what you think => Say what you think
        order: Google lost my reservation => no
        order: Set the house alarm please => no
        order: Laita hälytys päälle kun lähdet => no
        order: Set the alarm for seven => yes
        to: Kannst du eigentlich eine Nachricht schicken? => -
        to: Eine Nachricht an Eltern schreiben => -
        """

    /// The same for emails: "mailto" is bareEmail, the others are the answer while a mail's text is asked for.
    private static let mailTable = """
        mailto: Email TestPerson => TestPerson
        mailto: email Anna => Anna
        mailto: Email Anna. => Anna
        mailto: Mail Anna => Anna
        mailto: E-mail Anna please => Anna
        mailto: email mum => mum
        mailto: Email my boss => boss
        mailto: Email Anna Virtanen => Anna Virtanen
        mailto: Email Anna and Tom => Anna and Tom
        mailto: um, email Anna => Anna
        mailto: send an email to Tom => Tom
        mailto: send an email to tom => tom
        mailto: Send Tom an email => Tom
        mailto: Can you send Tom an e-mail? => Tom
        mailto: I need you to email Anna => Anna
        mailto: Write an email to Marketing => Marketing
        mailto: Email anna@example.com => anna@example.com
        mailto: Email Anna.Virtanen+work@mail.example.com. => Anna.Virtanen+work@mail.example.com
        mailto: send an email to tom@mail.com => tom@mail.com
        mailto: Send tom@e-mail.com an email => tom@e-mail.com
        mailto: Send mail@example.fi an email please => mail@example.fi
        mailto: Schreib Anna eine E-Mail => Anna
        mailto: Schreib eine Mail an Anna => Anna
        mailto: Kannst du Anna eine E-Mail schicken? => Anna
        mailto: Eine E-Mail an Anna schreiben => Anna
        mailto: E-Mail an Anna => Anna
        mailto: E-Mail an Anna schreiben => Anna
        mailto: E-Mail an anna@example.de => anna@example.de
        mailto: lähetä sähköposti Annalle => Annalle
        mailto: Lähetä Annalle sähköpostia => Annalle
        mailto: Voitko lähettää Annalle sähköpostin? => Annalle
        mailto: kirjoita meili Annalle => Annalle
        mailto: Email Anna that I am late => -
        mailto: Email Anna that the email came => -
        mailto: Email anna@example.com that I am late => -
        mailto: Email Anna hello => -
        mailto: Send Tom an email about the party => -
        mailto: Schreib Anna eine E-Mail, dass ich spät komme => -
        mailto: E-Mail an Anna, dass ich spät komme => -
        mailto: Lähetä sähköposti Annalle että olen myöhässä => -
        mailto: search my email for the flight => -
        mailto: did Anna email me? => -
        mailto: Email Anna? => -
        mailto: email is down => -
        mailto: write an email about the party => -
        mailto: read my emails from Tom => -
        mailto: open my email => -
        mailto: Email => -
        mailto: Send an email => -
        mailto: Email me => -
        mailto: Email address of Anna => -
        mailto: Email Template => -
        mailto: Email Marketing => -
        mailto: E-Mail Vorlage => -
        mailto: E-Mail Vorlagen => -
        mailto: E-Mail Adresse => -
        mailto: E-Mail Signatur => -
        mailto: E-Mail Passwort => -
        mailto: E-Mail Konto => -
        mailto: E-Mail Entwürfe => -
        mailto: E-Mail Anhang => -
        mailto: E-Mail Einstellungen => -
        mailto: E-Mail Konstantin => Konstantin
        mailto: mail an invoice to Tom => -
        mailto: mail@example.com is broken => -
        mailto: Send Anna the report by email => -
        mailto: Send Tom my email address => -
        mailto: Send an email to the team => -
        mailto: Text Anna => -
        mailto: Send a message to Tom => -
        mailto: Call Anna => -
        to: Email Anna => -
        to: Send Tom an email => -
        to: Text anna@example.com => -
        mailcancel [Anna]: cancel => yes
        mailcancel [Anna]: No, never mind => yes
        mailcancel [Anna]: Cancel the email => yes
        mailcancel [Anna]: no email => yes
        mailcancel [Anna]: don't send the email => yes
        mailcancel [Anna]: Don't email her => yes
        mailcancel [Anna]: keine E-Mail => yes
        mailcancel [Anna]: peruuta sähköposti => yes
        mailcancel [Anna]: No email from Tom yet => no
        mailcancel [Anna]: The email came => no
        mailorder [Anna]: set a timer for five minutes => yes
        mailorder [Anna]: search my email for the flight => yes
        mailorder [Anna]: Send an email to Tom saying hi => yes
        mailorder [Anna]: Send a message to Tom saying hi => yes
        mailorder [Anna]: Send an email to Anna that I'm late => no
        mailorder [Anna]: I'm late => no
        mailtext [Anna]: I'm late => I'm late
        mailtext [Anna]: tell her i'm late => I'm late
        mailtext [Anna]: Email her that i'm late => I'm late
        mailtext [Anna]: um, send an email to anna that the email came => The email came
        mailtext [Anna]: The email came => The email came
        mailtext [Anna]: Mail it to Tom => Mail it to Tom
        mailtext [Anna]: check your mail => Check your mail
        mailtext [Anna]: write her thanks for the email => Thanks for the email
        mailtext [Anna]: Write to Anna your email arrived => Your email arrived
        mailtext [Anna]: write thank you for your email => Thank you for your email
        mailtext [Anna]: write no email yet => No email yet
        mailtext [Anna]: write that email today => Write that email today
        mailtext [Anna]: um, write her thanks for the mail => Thanks for the mail
        mailtext [Anna]: Send her an email saying thanks for the email => Thanks for the email
        mailtext [Anna]: Schreib ich habe die Mail bekommen => Ich habe die Mail bekommen
        mailtext [Annalle]: kirjoita olen lähettänyt sähköpostin => Olen lähettänyt sähköpostin
        mailorder [Anna]: write her thanks for the email => no
        mailorder [Anna]: write no email yet => no
        mailcancel [Anna]: write no email yet => no
        mailto: Email Settings => -
        mailto: Email Signature => -
        mailto: Email Setup => -
        mailto: Email Inbox => -
        mailto: Email Draft => -
        mailto: Email Login => -
        mailto: Mail Server => -
        mailto: Email a@b.com; => -
        mailto: Email <a@b.com> => -
        mailto: Email mailto:a@b.com => -
        mailto: Email a.b@c.de,tom@x.com => -
        mailto: Email Anna Mail => -
        mailcancel [Anna]: Keine Mail => yes
        mailcancel [Annalle]: älä lähetä sähköpostia => yes
        mailcancel [Anna]: Keine E-Mail von Tom => no
        mailorder [Anna]: Send Tom an email: I'm late => yes
        mailorder [Anna]: send an email to Tom that I'm late => yes
        mailorder [Anna]: Schreib Tom eine E-Mail, dass ich später komme => yes
        mailorder [Annalle]: Kirjoita Tomille sähköposti että olen myöhässä => yes
        mailorder [Anna]: Send Tom an email when you land => no
        mailtext [Anna]: Email Anna that I'm late => I'm late
        mailtext [Anna]: send her an email saying I'm late => I'm late
        mailtext [Anna]: send an email to Anna that I'm late => I'm late
        mailtext [anna@example.com]: Email anna@example.com that I'm late => I'm late
        """

    func testTable() {
        for line in (Self.table + "\n" + Self.mailTable).components(separatedBy: "\n") {
            guard let colon = line.range(of: ": "), let arrow = line.range(of: " => ", options: .backwards) else { XCTFail(line); continue }
            let head = line[..<colon.lowerBound].components(separatedBy: " ["), to = head.count > 1 ? String(head[1].dropLast()) : ""
            let said = String(line[colon.upperBound..<arrow.lowerBound]), want = String(line[arrow.upperBound...])
            switch head[0] {
            case "to": XCTAssertEqual(MessageCore.bareTo(said) ?? "-", want, line)
            case "cancel": XCTAssertEqual(MessageCore.cancelled(said) ? "yes" : "no", want, line)
            case "order": XCTAssertEqual(MessageCore.otherOrder(said, to: to) ? "yes" : "no", want, line)
            case "email": XCTAssertEqual(MessageCore.asksEmail(said) ? "yes" : "no", want, line)
            case "mailto": XCTAssertEqual(MessageCore.bareEmail(said) ?? "-", want, line)
            case "mailcancel": XCTAssertEqual(MessageCore.cancelled(MessageCore.mailAnswer(said, to: to)) ? "yes" : "no", want, line)
            case "mailorder": XCTAssertEqual(MessageCore.otherOrder(MessageCore.mailAnswer(said, to: to), to: to) ? "yes" : "no", want, line)
            case "mailtext": XCTAssertEqual(MessageCore.text(MessageCore.mailAnswer(said, to: to), to: to), want, line)
            default: XCTAssertEqual(MessageCore.text(said, to: to), want, line)
            }
        }
    }
    func testMailDraft() {
        XCTAssertEqual(MessageCore.mailURL(to: "Anna", text: "Moved to 5 & 6?")?.absoluteString, "mailto:?body=Moved%20to%205%20%26%206%3F")
        XCTAssertEqual(MessageCore.mailURL(to: "anna@example.com", text: "Hyv\u{00e4}\n+1")?.absoluteString, "mailto:anna@example.com?body=Hyv%C3%A4%0D%0A%2B1")
        XCTAssertEqual(MessageCore.mailURL(to: "a@b.com?bcc=c@d.com", text: "x")?.absoluteString, "mailto:a@b.com%3Fbcc%3Dc@d.com?body=x", "nothing but one address")
    }
}
