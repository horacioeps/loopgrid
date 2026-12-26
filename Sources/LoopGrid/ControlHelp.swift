import LoopGridCore
import LoopGridRemote

/// Lo que dice el globo de ayuda (3 s con el ratón encima) de los controles que se identifican por su
/// nombre: las filas de los paneles y las opciones de compartir, secuencias, generar y Mac + iPad.
enum ControlHelp {
    static func text(_ id: String) -> String {
        if let t = fixed[id] { return t }
        // Los numerados («share.sec.0», «seq.step.3»): por su familia.
        if let dot = id.lastIndex(of: "."), let t = fixed[String(id[...dot])] { return t }
        return ""
    }

    static let fixed: [String: String] = [
        // Menú de un clip
        "slot.load": "Elige un fichero de audio y lo pone en esta casilla. También puedes arrastrarlo desde el Finder.",
        "slot.scratch": "Abre este clip en la página SCRATCH, para moverlo como un disco.",
        "slot.distinct": "Este clip es casi igual a otro de la columna: pone en su lugar uno distinto del mismo instrumento, de la canción o de tu librería.",
        "slot.morph": "Pasa poco a poco de lo que suena en esta columna a este clip. Si se parecen poco, va por otro clip intermedio.",
        "slot.morphBars": "Cuántos compases dura el fundido entre clips. Cada clic pasa al siguiente valor.",
        "slot.seq": "Abre las secuencias de esta columna: varios clips que se lanzan solos, uno detrás de otro.",
        "slot.degree-": "Baja el clip un grado dentro de la escala, para que siga afinado con lo demás.",
        "slot.degree+": "Sube el clip un grado dentro de la escala, para que siga afinado con lo demás.",
        "slot.degree0": "Devuelve el clip a su tono normal.",
        "slot.scale": "La escala por la que suben y bajan los clips. Cada clic pasa a la siguiente.",
        "slot.kind": "Loop: se repite y se ajusta al tempo. One-shot: suena una vez, tal cual. Automático: lo decide LoopGrid.",
        "slot.autoPitch": "Encendido, LoopGrid cambia el tono del clip para que case con el de la sesión.",
        "slot.finder": "Enseña en el Finder el fichero de audio de este clip.",
        "slot.copy": "Copia lo que LoopGrid ha medido del clip (tempo, tono, notas…) como texto JSON.",
        "slot.arm": "Prepara el clip para cortarlo en trozos y tocarlos en los pads. Luego, TROCEAR.",
        "slot.mark": "Añade o quita este clip de SELEC, el grupo que se lanza y se para a la vez.",
        "slot.clear": "Quita el clip de la casilla. El fichero de audio no se borra.",
        "slot.rename": "Cambia el nombre de esta columna.",
        "slot.sort": "Ordena esta columna de menos a más intensidad: arriba lo suave y con pocas notas; abajo, lo fuerte y lleno.",
        "slot.variant": "Cambia entre el sonido real de la canción y sus clones, uno detrás de otro. Si suena, entra en el mismo punto.",
        "tablet.on": "Enciende o apaga el mando por wifi. Apagado, nadie puede conectarse.",
        "tablet.copy": "Copia la dirección que hay que abrir en la tableta.",
        "tablet.code": "Cambia el código. Las tabletas conectadas se van y hay que escribir el nuevo.",
        // Manual y ajustes
        "manual.back": "Vuelve a la página en la que estabas.",
        "manual.file": "Enseña en el Finder el fichero del manual, en Markdown.",
        "slot.listen": "Suena solo en los auriculares, a compás, sin tocar lo que suena por los altavoces. Otra vez: parar.",
        "out.main": "Por dónde sale lo principal. De serie, la salida que tenga puesta el Mac. La tecla pasa a la siguiente.",
        "out.phones": "Por dónde sale lo que mandes a los auriculares. De serie, la misma que lo principal. La tecla pasa a la siguiente.",
        "out.vol-": "Baja el volumen de los auriculares; los altavoces no cambian.",
        "out.vol+": "Sube el volumen de los auriculares; los altavoces no cambian.",
        "out.align": "El Bluetooth llega tarde: con esto, los altavoces lo esperan y todo cuadra. Para tocar los pads, mejor apagado.",
        "out.trim-": "Los altavoces esperan 5 ms menos. Púlsalo si los altavoces se oyen después que los auriculares.",
        "out.trim+": "Los altavoces esperan 5 ms más. Púlsalo si los altavoces se oyen antes que los auriculares.",
        "out.track.": "Manda esta columna a los auriculares, y deja de salir por los altavoces. Otra vez: vuelve.",
        "out.none": "Para el clip suelto y devuelve todas las columnas a los altavoces.",
        "set.help": "Enciende o apaga estos globos (también con ⇧º).",
        "set.delay-": "El globo sale antes: menos segundos con el ratón quieto.",
        "set.delay+": "El globo tarda más: más segundos con el ratón quieto, hasta 30.",
        "set.text-": "Letra más pequeña en toda la ventana (⌘−).",
        "set.text+": "Letra más grande en toda la ventana (⌘+).",
        "set.hints": "Muestra u oculta la tecla pintada en cada control (también con º).",
        "set.sort": "Encendido, cada columna va siempre de menos a más intensidad: arriba lo suave, abajo lo fuerte y lleno.",
        // Compartir
        "share.sec.": "Cuánto se comparte: los últimos segundos que han sonado.",
        "share.square": "El vídeo sale cuadrado, para publicaciones.",
        "share.vertical": "El vídeo sale vertical, para historias y reels.",
        "share.title": "Escribe el nombre del tema dentro del vídeo.",
        "share.video": "Hace un vídeo con lo que acaba de sonar y abre el menú de compartir del Mac.",
        "share.audio": "Guarda solo el audio de lo que acaba de sonar y abre el menú de compartir del Mac.",
        "share.folder": "Abre la carpeta donde se guardan los trozos compartidos.",
        "share.link.video": "Sube el vídeo a tu servidor y copia un enlace para enviarlo. Dura 30 días.",
        "share.link.audio": "Sube el audio a tu servidor y copia un enlace para enviarlo. Dura 30 días.",
        "share.link.copy": "Vuelve a copiar el último enlace.",
        "share.link.open": "Abre el último enlace en el navegador, para ver lo que verán los demás.",
        "share.link.remove": "Borra del servidor lo del último enlace: deja de funcionar para todo el mundo.",
        // Secuencias
        "seq.back": "Quita la última escena que has añadido a la secuencia.",
        "seq.play": "Lanza los clips de la columna en ese orden y vuelve a empezar al acabar.",
        "seq.save": "Guarda la secuencia encima de la columna, para tocarla con un clic. Si ya está guardada, la quita.",
        "seq.bars": "Cuánto suena cada clip antes de pasar al siguiente. Cada clic cambia el valor.",
        "seq.fav.": "Secuencia guardada por ti. Clic: tocarla, o dejarla si ya suena.",
        "seq.sug.": "Secuencia propuesta por LoopGrid: los pasos entre clips que mejor encajan. Clic: tocarla o dejarla.",
        // Generar
        "gen.min-": "Baja la nota mínima: salen más combinaciones, aunque encajen peor.",
        "gen.min+": "Sube la nota mínima: salen solo las que mejor encajan.",
        "gen.routes": "Busca los mejores recorridos entre paisajes: una subida, un arco y una bajada de energía.",
        "gen.bars": "Cuántos compases dura cada paso del camino. Cada clic cambia el valor.",
        "gen.stop": "Para el camino. Lo que suena sigue sonando.",
        "gen.route.": "Toca este camino: va de un paisaje al siguiente fundiéndolos.",
        // Mac + iPad
        "link.auto": "LoopGrid decide qué maneja el Launch Control: el iPad si está por cable con un tema abierto y el Mac no suena; si no, este Mac.",
        "link.mac": "El Launch Control maneja siempre este Mac.",
        "link.pad": "El Launch Control maneja siempre el iPad.",
        "link.visible": "El Launch Control maneja el plato que tengas a la vista.",
        "link.a": "El Launch Control maneja siempre el plato A.",
        "link.b": "El Launch Control maneja siempre el plato B.",
        "link.theirs": "Empieza a tocar a la vez con el iPad, usando el tema que tiene abierto el iPad.",
        "link.mine": "Empieza a tocar a la vez con el iPad, usando el tema que tiene abierto este Mac.",
        "link.soundPad": "El sonido sale por el iPad.",
        "link.soundMac": "El sonido sale por este Mac.",
        "link.stop": "Cada aparato vuelve a ir por su cuenta.",
    ]

    static func session(_ a: KeyboardMap.Action) -> String {
        switch a {
        case .sessionNew: return "Empieza una sesión vacía. Si hay cambios sin guardar, pregunta antes."
        case .sessionOpen: return "Abre una sesión desde cualquier carpeta."
        case .sessionSave: return "Guarda la sesión: clips, volúmenes, efectos, tempo y tono."
        case .sessionSaveAs: return "Guarda una copia con otro nombre. La de antes se queda como estaba."
        case .sessionSort: return "Ordena una vez todas las columnas de menos a más intensidad: arriba lo suave, abajo lo fuerte y lleno."
        case .sessionAutoSort: return "Mantiene siempre las columnas de menos a más intensidad: arriba lo suave, abajo lo fuerte y las vacías al final. Se guarda con la sesión."
        case .sessionFolder: return "Abre en el Finder la carpeta donde están tus sesiones."
        case .sessionExport: return "Crea un proyecto de Ableton Live con todos los clips de la parrilla."
        case .ui("export.sounding"): return "Crea un proyecto de Ableton Live solo con los clips que suenan ahora."
        default: return ""
        }
    }

    static func effect(_ k: EffectKind) -> String {
        switch k {
        case .none: return "Quita el efecto de este hueco."
        case .filter: return "Filtro: quita los agudos; cuanto más mando, más apagado suena."
        case .delay: return "Delay: ecos al compás que van de un lado a otro."
        case .reverb: return "Reverb: suena como dentro de una sala; con más mando, más lejos."
        case .distortion: return "Distorsión: ensucia el sonido y le da más fuerza."
        case .chorus: return "Chorus: ensancha el sonido, como si lo tocaran varios a la vez."
        case .highpass: return "Filtro HP: quita los graves; sirve para dejar sitio al bajo o preparar una subida."
        case .phaser: return "Phaser: un barrido suave que va y viene."
        case .flanger: return "Flanger: un barrido metálico, como un avión que pasa."
        case .tremolo: return "Trémolo: el volumen sube y baja al compás."
        case .autopan: return "Autopan: el sonido va de izquierda a derecha al compás."
        case .gate: return "Gate: corta el sonido a trozos cortos, al compás."
        case .bitcrusher: return "Bitcrusher: sonido digital roto, como de consola antigua."
        case .compressor: return "Compresor: iguala lo flojo y lo fuerte; suena más lleno."
        case .ringmod: return "Ring mod: sonido metálico, de campana o robot."
        case .width: return "Ancho: abre el sonido hacia los lados."
        }
    }

    static func quantum(_ q: Double) -> String {
        switch q {
        case 0: return "Lo que lances entra al momento, sin esperar."
        case 1: return "Lo que lances entra en el siguiente tiempo del compás."
        case 2: return "Lo que lances entra en el siguiente medio compás."
        case 4: return "Lo que lances entra al empezar el siguiente compás."
        default: return "Lo que lances espera al siguiente grupo de \(Int(q / 4)) compases."
        }
    }

    static func page(_ p: AppModel.Page) -> String {
        switch p {
        case .clips: return "CLIPS: la parrilla. Cada columna es una pista y cada casilla, un loop; en cada pista suena uno a la vez."
        case .pads: return "PADS: toca la batería con el ratón o el teclado, graba patrones y aprende con lecciones."
        case .scratch: return "SCRATCH: arrastra un clip que suena como si fuera un disco."
        case .scapes: return "PAISAJES: combinaciones de clips listas para sonar con un clic: las que trae hechas cada canción, las que ya has tocado y otras nuevas."
        case .news: return "NOVEDADES: lo que trae cada versión, con casillas para tachar lo que ya has probado."
        case .manual: return "MANUAL: el libro del programa, con todo explicado despacio. Los globos de ayuda llevan a su apartado."
        case .wiring: return "CONEXIONES: un mapa de lo que hay conectado a este Mac, por dónde va, con qué versión y cuánto tarda."
        }
    }
}
