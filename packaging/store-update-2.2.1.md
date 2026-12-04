# Microsoft Store release notes for 2.2.1.0

The "What's new" field for each language (1,500 characters at most). All 25 Store languages match `packaging/msix/descriptions.json` and `packaging/store-listing.md`.

## en-US

Smoother startup and low-memory stability: fixes a freeze on integrated graphics with 8 GB RAM or less by starting in Lite, staying within the Windows GPU memory budget, and lowering detail promptly while keeping the window responsive. Includes bundled precompiled DirectX 12 shader caches (retail Agility SDK 1.621.0) for NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4), and Intel Arc B-Series / Core Ultra Series 2–3 GPUs, with automatic live shader compilation when a GPU or driver does not match. Also adds a PSDB status row in Benchmark Results and diagnostics, and full Xbox controller support for playback, Interactive Explore, and the Benchmark dialog (pause, hold Menu, and release to open Run benchmark).

## zh-TW

更流暢的啟動與低記憶體穩定性：修正 8 GB 以下記憶體整合式顯示晶片上的凍結問題，啟動時改用精簡模式、嚴格遵守 Windows GPU 記憶體預算，並在畫面變慢時迅速降階且保持視窗回應。內建正式版 DirectX 12 Agility SDK 1.621.0 與預編譯著色器快取，涵蓋 NVIDIA GeForce（Turing/Ampere/Ada/Blackwell）、AMD Radeon（RDNA 3/4）與 Intel Arc B 系列／Core Ultra 2–3 系列 GPU，當 GPU 或驅動程式不符合時自動退回即時編譯。並加入 PSDB 狀態列，以及完整的 Xbox 控制器支援（播放、互動探索與基準測試視窗，暫停後長按並放開 Menu 開啟基準測試）。

## zh-CN

更流畅的启动与低内存稳定性：修复 8 GB 及以下内存集成显卡上的卡死问题，启动时自动进入精简模式、遵守 Windows GPU 内存预算，并在帧率过慢时迅速降级同时保持窗口响应。内置正式版 DirectX 12 Agility SDK 1.621.0 与预编译着色器缓存，覆盖 NVIDIA GeForce（Turing/Ampere/Ada/Blackwell）、AMD Radeon（RDNA 3/4）及 Intel Arc B 系列／Core Ultra 2–3 系列 GPU，当 GPU 或驱动程序不匹配时自动回退至实时编译。并加入 PSDB 状态行，以及完整的 Xbox 手柄支持（播放、交互探索与基准测试窗口，暂停后长按并松开 Menu 打开基准测试）。

## ja-JP

よりスムーズな起動と省メモリ環境での安定性を向上：RAM 8 GB 以下の内蔵グラフィックスで発生していたフリーズを修正し、Lite モードでの起動、Windows GPU メモリ予算内での動作、応答性を保った素早い品質調整に対応しました。製品版 DirectX 12 Agility SDK 1.621.0 とプリコンパイル済みシェーダーキャッシュを同梱（NVIDIA GeForce Turing/Ampere/Ada/Blackwell、AMD Radeon RDNA 3/4、Intel Arc B シリーズ／Core Ultra 2–3 シリーズ対応）。GPU やドライバーが一致しない場合は自動でライブコンパイルに切り替わります。PSDB 状態行を追加し、再生、探索、ベンチマーク画面のフル Xbox コントローラー操作（一時停止中に Menu を長押しして離すとベンチマーク）にも対応しました。

## ko-KR

더 부드러운 시작과 저메모리 안정성: RAM 8 GB 이하 내장 그래픽에서 발생하던 멈춤 현상을 수정해 Lite 모드로 시작하고 Windows GPU 메모리 한도 내에서 동작하며, 창 응답성을 유지하면서 빠르게 세부 설정을 낮춥니다. 정식 DirectX 12 Agility SDK 1.621.0과 사전 컴파일된 셰이더 캐시(NVIDIA GeForce Turing/Ampere/Ada/Blackwell, AMD Radeon RDNA 3/4, Intel Arc B 시리즈/Core Ultra 2–3 시리즈)를 포함하며, GPU나 드라이버가 일치하지 않으면 자동으로 실시간 컴파일로 전환됩니다. PSDB 상태 행과 재생, 인터랙티브 탐색, 벤치마크 창 전체의 Xbox 컨트롤러 지원(일시정지 후 Menu를 길게 눌렀다가 놓아 벤치마크 열기)도 추가했습니다.

## fr-FR

Démarrage plus fluide et stabilité sur PC à mémoire limitée : corrige un blocage sur graphiques intégrés avec 8 Go de RAM ou moins en démarrant en mode Lite, en respectant le budget mémoire GPU Windows et en réduisant rapidement les détails tout en gardant la fenêtre réactive. Inclut des caches de shaders DirectX 12 précompilés (Agility SDK 1.621.0 final) pour NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) et Intel Arc série B / Core Ultra séries 2–3, avec compilation directe automatique si le GPU ou le pilote ne correspond pas. Ajoute aussi une ligne PSDB dans les résultats et la prise en charge complète de la manette Xbox (lecture, exploration et fenêtre de benchmark : pause, maintenir puis relâcher Menu).

## de-DE

Flüssigerer Start und Stabilität bei wenig Arbeitsspeicher: Behebt ein Einfrieren auf integrierter Grafik mit 8 GB RAM oder weniger durch Start im Lite-Modus, Einhaltung des Windows-GPU-Speicherbudgets und rasche Detailanpassung bei reaktionsfähigem Fenster. Enthält vorkompilierte DirectX-12-Shader-Caches (Retail Agility SDK 1.621.0) für NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) und Intel Arc B-Serie / Core Ultra Serie 2–3, mit automatischer Live-Kompilierung bei nicht passender GPU oder Treiberversion. Dazu eine PSDB-Statuszeile sowie vollständige Xbox-Controller-Steuerung für Wiedergabe, Explore-Modus und Benchmark-Dialog (pausieren, Menü gedrückt halten und loslassen).

## es-ES

Inicio más fluido y mayor estabilidad con poca memoria: corrige un bloqueo en gráficos integrados con 8 GB de RAM o menos iniciando en modo Lite, respetando el presupuesto de memoria GPU de Windows y bajando el detalle con rapidez sin congelar la ventana. Incluye cachés de shaders DirectX 12 precompilados (Agility SDK 1.621.0 comercial) para NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) e Intel Arc serie B / Core Ultra series 2–3, con compilación en vivo automática cuando la GPU o el controlador no coinciden. Añade además una fila PSDB en Resultados y compatibilidad completa con mando Xbox en reproducción, exploración y diálogo de pruebas (pausa, mantén pulsado Menú y suéltalo).

## it-IT

Avvio più fluido e stabilità con poca memoria: corregge un blocco su grafica integrata con 8 GB di RAM o meno avviando in modalità Lite, rispettando il budget di memoria GPU di Windows e riducendo subito i dettagli mantenendo la finestra reattiva. Include cache shader DirectX 12 precompilate (Agility SDK 1.621.0 retail) per NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) e Intel Arc serie B / Core Ultra serie 2–3, con compilazione live automatica quando GPU o driver non corrispondono. Aggiunge inoltre una riga PSDB nei risultati e il supporto completo del controller Xbox per riproduzione, modalità Esplora e finestra Benchmark (metti in pausa, tieni premuto Menu e rilascia).

## pt-BR

Inicialização mais fluida e estabilidade com pouca memória: corrige um travamento em gráficos integrados com 8 GB de RAM ou menos, iniciando no modo Lite, respeitando o limite de memória de GPU do Windows e reduzindo detalhes rapidamente mantendo a janela responsiva. Inclui caches de shaders DirectX 12 pré-compilados (Agility SDK 1.621.0 final) para NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) e Intel Arc série B / Core Ultra séries 2–3, com compilação ao vivo automática quando a GPU ou o driver não corresponder. Também adiciona uma linha PSDB nos resultados e suporte completo ao controle Xbox na reprodução, Exploração e janela de benchmark (pause, segure Menu e solte).

## ru-RU

Более плавный запуск и стабильность при малом объёме памяти: исправлено зависание на встроенной графике с 8 ГБ ОЗУ или меньше — приложение запускается в режиме Lite, соблюдает лимит видеопамяти Windows и быстро снижает детализацию, сохраняя отзывчивость окна. Включены предкомпилированные кэши шейдеров DirectX 12 (релизный Agility SDK 1.621.0) для NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) и Intel Arc серии B / Core Ultra серий 2–3 с автоматическим переходом на обычную компиляцию при несовпадении GPU или драйвера. Также добавлены строка PSDB в результатах и полная поддержка геймпада Xbox для просмотра, режима Explore и окна бенчмарка (пауза, затем удерживайте и отпустите Menu).

## pl-PL

Płynniejsze uruchamianie i stabilność przy małej ilości pamięci: naprawia zawieszanie na zintegrowanej grafice z 8 GB RAM lub mniej, uruchamiając się w trybie Lite, pilnując limitu pamięci GPU w Windows i szybko obniżając detale przy zachowaniu responsywności okna. Zawiera wbudowane wstępnie skompilowane pamięci podręczne shaderów DirectX 12 (finalny Agility SDK 1.621.0) dla NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) i Intel Arc serii B / Core Ultra serii 2–3 z automatyczną kompilacją na żywo, gdy GPU lub sterownik nie pasuje. Dodano też wiersz PSDB w wynikach oraz pełną obsługę kontrolera Xbox w odtwarzaniu, trybie Explore i oknie testów (wstrzymaj, przytrzymaj i puść Menu).

## nl-NL

Soepelere start en stabiliteit bij weinig geheugen: verhelpt vastlopen op geïntegreerde graphics met 8 GB RAM of minder door in Lite te starten, binnen het Windows GPU-geheugenbudget te blijven en snel details te verlagen terwijl het venster blijft reageren. Bevat meegeleverde voorgecompileerde DirectX 12-shadercaches (retail Agility SDK 1.621.0) voor NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) en Intel Arc B-serie / Core Ultra serie 2–3, met automatische live-compilatie als een GPU of stuurprogramma niet overeenkomt. Voegt ook een PSDB-statusrij toe en volledige Xbox-controllerondersteuning voor afspelen, Explore en het benchmarkvenster (pauzeer, houd Menu ingedrukt en laat los).

## tr-TR

Daha akıcı başlangıç ve düşük bellek kararlılığı: 8 GB veya daha az RAM'li dahili grafiklerdeki donmayı Lite modunda başlayarak, Windows GPU bellek sınırına uyarak ve pencere yanıtını korurken ayrıntıyı hızla düşürerek giderir. NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) ve Intel Arc B Serisi / Core Ultra 2–3 Serisi GPU'lar için önceden derlenmiş DirectX 12 gölgelendirici önbellekleri (sürüm Agility SDK 1.621.0) içerir; GPU veya sürücü eşleşmediğinde otomatik canlı derlemeye geçer. Ayrıca PSDB durum satırı ve oynatma, Keşfet modu ile kıyaslama penceresi için tam Xbox oyun kumandası desteği sunar (duraklatın, Menu tuşuna basılı tutup bırakın).

## sv-SE

Smidigare start och stabilitet vid lite minne: åtgärdar frysning på integrerad grafik med 8 GB RAM eller mindre genom att starta i Lite, hålla sig inom Windows GPU-minnesbudget och snabbt sänka detaljnivån med bibehållen fönsterrespons. Innehåller medföljande förkompilerade DirectX 12-shadercacher (slutlig Agility SDK 1.621.0) för NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) och Intel Arc B-serien / Core Ultra serie 2–3, med automatisk direktkompilering när en GPU eller drivrutin inte matchar. Lägger även till en PSDB-rad i resultat samt fullt stöd för Xbox-handkontroll vid uppspelning, Explore och benchmarkdialogen (pausa, håll ned Meny och släpp).

## ar-SA

بدء تشغيل أكثر سلاسة واستقرارًا مع الذاكرة المحدودة: يعالج التجمّد على الرسوميات المدمجة بذاكرة 8 غيغابايت أو أقل عبر البدء بوضع Lite والالتزام بحد ذاكرة GPU في Windows وخفض التفاصيل سريعًا مع بقاء النافذة مستجيبة. يتضمن ذاكرات تخزين مؤقت لمظللات DirectX 12 المُجمَّعة مسبقًا (Agility SDK 1.621.0 النهائي) لبطاقات NVIDIA GeForce (Turing/Ampere/Ada/Blackwell) وAMD Radeon (RDNA 3/4) وIntel Arc B-Series / Core Ultra 2–3، مع الرجوع التلقائي للتجميع المباشر عند عدم تطابق البطاقة أو التعريف. كما يضيف صف حالة PSDB ودعمًا كاملاً لوحدة تحكم Xbox للتشغيل والاستكشاف ونافذة الاختبار (أوقف مؤقتًا، ثم اضغط مطولاً على Menu واتركه).

## hi-IN

सहज शुरुआत और कम मेमोरी पर बेहतर स्थिरता: 8 GB या उससे कम RAM वाले इंटीग्रेटेड ग्राफ़िक्स पर फ़्रीज़ की समस्या ठीक की गई—ऐप Lite मोड में शुरू होता है, Windows GPU मेमोरी सीमा में रहता है, और विंडो को उत्तरदायी रखते हुए विवरण जल्दी कम करता है। इसमें NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) और Intel Arc B-Series / Core Ultra 2–3 GPU के लिए पहले से संकलित DirectX 12 शेडर कैश (रिटेल Agility SDK 1.621.0) शामिल हैं; GPU या ड्राइवर मेल न खाने पर ऐप स्वतः लाइव संकलन करता है। साथ ही PSDB पंक्ति और प्लेबैक, Explore व बेंचमार्क संवाद के लिए पूर्ण Xbox नियंत्रक समर्थन शामिल है (पॉज़ करें, Menu दबाए रखें और छोड़ें)।

## th-TH

เปิดแอปได้ลื่นขึ้นและเสถียรกว่าเดิมบนเครื่องแรมน้อย: แก้ปัญหาค้างบนกราฟิกในตัวที่มี RAM 8 GB หรือน้อยกว่า โดยเริ่มในโหมด Lite ควบคุมการใช้หน่วยความจำ GPU ตามขีดจำกัดของ Windows และลดรายละเอียดอย่างรวดเร็วโดยหน้าต่างยังตอบสนอง มาพร้อมแคชเชดเดอร์ DirectX 12 ที่คอมไพล์ไว้ล่วงหน้า (Agility SDK 1.621.0 รุ่นจริง) สำหรับ NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) และ Intel Arc B-Series / Core Ultra ซีรีส์ 2–3 โดยจะคอมไพล์สดอัตโนมัติเมื่อ GPU หรือไดรเวอร์ไม่ตรงกัน เพิ่มแถว PSDB และรองรับคอนโทรลเลอร์ Xbox เต็มรูปแบบทั้งการเล่น โหมด Explore และหน้าต่างทดสอบ (หยุดชั่วคราว กดปุ่ม Menu ค้างไว้แล้วปล่อย)

## vi-VN

Khởi động mượt hơn và ổn định hơn trên máy ít bộ nhớ: khắc phục lỗi treo trên đồ họa tích hợp có RAM từ 8 GB trở xuống bằng cách khởi động ở chế độ Lite, tuân thủ giới hạn bộ nhớ GPU của Windows và hạ chi tiết kịp thời mà cửa sổ vẫn phản hồi. Đi kèm bộ đệm shader DirectX 12 biên dịch sẵn (Agility SDK 1.621.0 bản thương mại) cho GPU NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) và Intel Arc B-Series / Core Ultra dòng 2–3, tự động biên dịch trực tiếp khi GPU hoặc trình điều khiển không khớp. Bổ sung dòng trạng thái PSDB và hỗ trợ đầy đủ tay cầm Xbox cho phát phim, Explore và hộp thoại benchmark (tạm dừng, giữ nút Menu rồi thả ra).

## id-ID

Peluncuran lebih mulus dan stabil di PC bermemori terbatas: memperbaiki hang pada grafis terintegrasi dengan RAM 8 GB atau kurang dengan memulai di mode Lite, mematuhi batas memori GPU Windows, dan menurunkan detail dengan cepat sambil menjaga jendela tetap responsif. Menyertakan cache shader DirectX 12 prakompilasi (Agility SDK 1.621.0 ritel) untuk GPU NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4), dan Intel Arc B-Series / Core Ultra Seri 2–3, dengan kompilasi langsung otomatis jika GPU atau driver tidak cocok. Juga menambahkan baris status PSDB serta dukungan penuh kontroler Xbox untuk pemutaran, Explore, dan dialog benchmark (jeda, tahan Menu, lalu lepaskan).

## cs-CZ

Plynulejší spouštění a stabilita při menší paměti: opravuje zamrzání na integrované grafice s 8 GB RAM nebo méně spuštěním v režimu Lite, dodržováním rozpočtu paměti GPU ve Windows a rychlým snížením detailů při zachování odezvy okna. Obsahuje předkompilované mezipaměti shaderů DirectX 12 (finální Agility SDK 1.621.0) pro GPU NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) a Intel Arc řady B / Core Ultra řady 2–3 s automatickou živou kompilací, pokud GPU nebo ovladač neodpovídá. Přidává také řádek PSDB a plnou podporu ovladače Xbox pro přehrávání, režim Explore a dialog benchmarku (pozastavte, podržte Menu a uvolněte).

## uk-UA

Плавніший запуск і стабільність за малого обсягу пам'яті: виправлено зависання на вбудованій графіці з 8 ГБ ОЗП або менше — застосунок запускається в режимі Lite, дотримується ліміту відеопам'яті Windows і швидко знижує деталізацію, зберігаючи чуйність вікна. Містить попередньо скомпільовані кеші шейдерів DirectX 12 (релізний Agility SDK 1.621.0) для NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) та Intel Arc серії B / Core Ultra серій 2–3 з автоматичною компіляцією наживо, якщо GPU або драйвер не збігається. Також додано рядок PSDB та повну підтримку контролера Xbox для відтворення, Explore й вікна бенчмарка (пауза, потім утримуйте й відпустіть Menu).

## da-DK

Glattere opstart og stabilitet med begrænset hukommelse: retter en frysning på integreret grafik med 8 GB RAM eller mindre ved at starte i Lite, holde sig inden for Windows' GPU-hukommelsesbudget og hurtigt sænke detaljer, mens vinduet forbliver responsivt. Indeholder forkompilerede DirectX 12-shader-cacher (endelig Agility SDK 1.621.0) til NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) og Intel Arc B-serien / Core Ultra serie 2–3, med automatisk live-kompilering hvis GPU eller driver ikke matcher. Tilføjer også en PSDB-række samt fuld Xbox-controllerunderstøttelse til afspilning, Explore og benchmarkdialogen (sæt på pause, hold Menu nede og slip).

## nb-NO

Jevnere oppstart og stabilitet med begrenset minne: retter en frys på integrert grafikk med 8 GB RAM eller mindre ved å starte i Lite, holde seg innenfor Windows' GPU-minnebudsjett og raskt senke detaljnivået mens vinduet forblir responsivt. Inneholder forhåndskompilerte DirectX 12-shader-hurtigbuffere (endelig Agility SDK 1.621.0) for NVIDIA GeForce (Turing/Ampere/Ada/Blackwell), AMD Radeon (RDNA 3/4) og Intel Arc B-serien / Core Ultra serie 2–3, med automatisk vanlig kompilering når GPU eller driver ikke samsvarer. Legger også til en PSDB-rad samt full Xbox-kontrollerstøtte for avspilling, Explore og benchmarkdialogen (sett på pause, hold Menu nede og slipp).

## fi-FI

Sujuvampi käynnistys ja vakaus vähämuistisilla tietokoneilla: korjaa jäätymisen integroidulla grafiikalla (8 Gt RAM tai vähemmän) käynnistämällä Lite-tilassa, pysymällä Windowsin GPU-muistibudjetissa ja laskemalla yksityiskohtia nopeasti ikkunan pysyessä reagoivana. Sisältää esikäännetyt DirectX 12 -varjostinvälimuistit (julkaistu Agility SDK 1.621.0) NVIDIA GeForce (Turing/Ampere/Ada/Blackwell)-, AMD Radeon (RDNA 3/4)- ja Intel Arc B-sarjan / Core Ultra 2–3 -näytönohjaimille, ja siirtyy automaattisesti tavalliseen käännökseen, jos näytönohjain tai ohjain ei täsmää. Lisää myös PSDB-rivin sekä täyden Xbox-ohjaintuen toistoon, Explore-tilaan ja testivalikkoon (keskeytä, pidä Menu painettuna ja vapauta).
