import Foundation

/// Qué trae cada versión, a grandes rasgos, para el botón ⓘ de las apps (de momento, el iPad).
/// Al subir la versión en `ipad/project.yml`, añadir arriba su entrada.
public enum ReleaseNotes {
    public struct Entry: Identifiable, Sendable {
        /// Versión de la app del iPad ("0.5").
        public let id: String
        /// Versión de LoopGrid en el Mac con la que salió (mismo núcleo).
        public let mac: String
        public let date: String
        public let items: [String]

        public init(id: String, mac: String, date: String, items: [String]) {
            self.id = id
            self.mac = mac
            self.date = date
            self.items = items
        }
    }

    /// Lo propio del Mac (lo del núcleo sale en las notas del iPad, con su versión del Mac).
    public static let mac: [Entry] = [
        Entry(id: "v46", mac: "v46", date: "25-12-2026", items: [
            "Compartir con un enlace: en ⌥P, E (vídeo) o R (audio) sube el trozo a tu servidor y copia el enlace. Dura 30 días y se retira con ⌫.",
            "Versión a la vista: arriba a la derecha, el número de versión y la fecha y hora de compilación.",
            "Arreglado: al parar todo y lanzar enseguida un paisaje, faltaba el clip que estuviera sonando antes.",
        ]),
        Entry(id: "v45", mac: "v45", date: "25-12-2026", items: [
            "Tono de cada clip por grados: en el menú de un clip (↓ y su tecla), + y − lo suben o bajan dentro de la escala, y se ve cuánto queda en ella. La escala (dórica, frigia, flamenca…), en el panel de Tono.",
            "Secuencias por columna: encima de cada pista, sus favoritas y las sugeridas. Un clic la toca; «+» (⌃1 a ⌃8) para teclear una, como 1-1-3-4, y guardarla.",
            "Generar paisajes: en PAISAJES, «Generar» (A) combina tus clips por tipo, con nota mínima, y busca los mejores caminos entre ellos para tocarlos fundidos.",
            "Fundir dos clips de una columna: menú de un clip, V. Si se parecen poco, pasa por otro que haga de puente. El mando sale encima de la columna.",
            "Compartir un trozo: ⌥P saca los últimos 15, 30 o 60 segundos en vídeo o audio, sin haber grabado.",
            "Órdenes por voz: ⇧P y habla: «más rápido», «quita la voz», «pon el bajo 3», «estribillo». Todo se reconoce en el Mac.",
            "Partes de la canción: intro, estrofa, estribillo… encima de la parrilla; al pulsar una entran sus clips.",
            "Claude maneja LoopGrid: con la app abierta, desde Claude Code en este proyecto.",
            "A Ableton solo lo que suena: ⌥⏎, encima de la parrilla.",
            "AUTO más despacio: ⌃. alarga las frases a 16 o 32 compases.",
            "AUTO probar: ⌃9 busca transiciones nuevas entre los clips con más estrellas.",
            "NOVEDADES: esta lista, para ir tachando lo que pruebas (⌘5; X marca, F deja solo lo que falta).",
        ]),
        Entry(id: "v44", mac: "v44", date: "25-12-2026", items: [
            "Barra de arriba ordenada: todos los botones del mismo alto y cada tecla en su fila, debajo de su control, sin taparlo.",
            "Botón «Atajos» (º): muestra u oculta de golpe las teclas pintadas en toda la ventana. También en el menú Ver.",
        ]),
        Entry(id: "v43", mac: "v43", date: "18-12-2026", items: [
            "El Launch Control enchufado al Mac maneja el iPad en Autónomo, por el cable USB o la wifi. Panel «Mac + iPad» (⇧Ñ): automático, este Mac o el iPad; y el plato que se ve, el A o el B.",
            "En el aparato: Shift + Mute/Select cambia entre el Mac y el iPad; Shift + Track ‹ ›, plato A o B. Al cambiar, los faders esperan a pasar por el volumen de cada pista: nada da saltos.",
            "JUNTOS: el mismo tema en el Mac y en el iPad, en el mismo compás. Suena uno (se elige cuál) y se toca desde cualquiera de los dos.",
        ]),
        Entry(id: "v41", mac: "v41", date: "07-12-2026", items: [
            "DOS PLATOS en el Mac, como en el iPad: otro tema en el plato B, sonando a la vez que el A, a su tempo y en su compás.",
            "Abajo, PLATOS: A y B (⇧← ⇧→ cambian el que se ve en la parrilla y el mezclador), el crossfader (⌥← ⌥→, ⌥↓ al centro), la curva (⌥↑) y la tonalidad: de A, de B o intermedia (⇧↑).",
            "⇧↓: cargar un tema en el B, guardar el mashup de los dos platos (Música › LoopGrid › Mashups) o abrir uno; espacio para los dos.",
        ]),
        Entry(id: "v40", mac: "v40", date: "07-12-2026", items: [
            "Teclado en todas partes, con la tecla pintada en cada control: PADS, SCRATCH, PAISAJES, SELEC y el menú de un clip.",
            "PADS: 5 banco, 6 BATERÍA/NOTAS, T REC, Y metrónomo, U cuantizar, I O swing, G REPEAT, J deshacer, K ×2, L borrar pad, B lecciones…; ⌥ + flechas y ⌥⏎ para el patrón.",
            "SCRATCH: 1-8 la pista, Q W E R zoom, F CORTE y H J K el disco (parado, atrás, adelante) mientras se mantienen.",
            "PAISAJES: V vista, 1-5 los siguientes, ↑ ↓ marcar, L lanzar, S estrella, T TRAVESÍA; en TRAVESÍA y MORPHING, todo su panel y el crossfader (, .).",
            "⇥ SELEC con el teclado (la tecla de un clip lo marca) y ↓ el menú de un clip (lo del clic derecho, con letras).",
        ]),
        Entry(id: "v39", mac: "v39", date: "07-12-2026", items: [
            "Efectos, tono, cuantizar y sesión salen encima de la ventana con sus teclas pintadas dentro; mientras están abiertos, el teclado es suyo y esc los cierra.",
            "Efectos: cada hueco es una fila del teclado (1… / Q… / A…): encender, knob − y + (de 5 en 5; mantenida, sigue), efecto anterior y siguiente, quitar.",
            "Tono: las 12 notas en la fila de los números (1 = C … ¡ = B). Cuantizar: 1-5. Sesión: N, A, G, C, D, S, F, E, y ↑ ↓ ⏎ para abrir una guardada.",
            "«¿Y ahora?»: ⌥9 ⌥O ⌥L eligen las tarjetas y ⌥. pide otras.",
        ]),
        Entry(id: "v38", mac: "v38", date: "06-12-2026", items: [
            "Tamaño de la letra: A− / A+ arriba a la derecha (o ⌘− / ⌘+, ⌘0 para el 100 %), del 80 % al 200 %. Crece todo: clips, mezclador, botones y las teclas pintadas.",
            "Con la letra grande, la barra de arriba pasa a dos filas para que la ventana quepa en la pantalla.",
        ]),
        Entry(id: "v37", mac: "v37", date: "06-12-2026", items: [
            "Teclado: cada control lleva su tecla pintada encima (º las enseña u oculta).",
            "1-8 / Q-I / A-K / Z-, lanzan los clips de las escenas 1-4 (una columna de teclas = una pista) y 9 O L . las escenas; con ⇧, las 5-8.",
            "⌥ + el mismo bloque: parar pista, mute, solo y efectos. ⌃: volumen y los botones de AUTO.",
            "⏎ play, espacio parar, ← → página, + − BPM, ' ¡ tono, ç mayor/menor, ` cuantizar, 0 AUTO, P ¿Y ahora?, Ñ ARMAR, ´ TROCEAR, < esta ventana.",
        ]),
        Entry(id: "v36", mac: "v36", date: "28-11-2026", items: [
            "Se ve en claro u oscuro, como tengas el Mac.",
            "Botón ⓘ arriba a la derecha: versión y qué trae cada versión.",
        ]),
    ]

    public static let pad: [Entry] = [
        Entry(id: "0.9.5", mac: "v43", date: "18-12-2026", items: [
            "El Launch Control enchufado al Mac maneja también este aparato en Autónomo, por el cable USB o la wifi. Y al revés: enchufado aquí, puede manejar el Mac.",
            "JUNTOS: el mismo tema aquí y en el Mac, en el mismo compás. Suena uno (se elige cuál) y se toca desde cualquiera de los dos.",
            "Todo en «Mac y Launch Control»: toca el botón del Mac, arriba a la derecha, junto a «?», o el menú de la sesión.",
            "«?», «Aa» y ⓘ pasan a la tira de los platos: en un iPad de 11\" quedaban fuera de la pantalla.",
        ]),
        Entry(id: "0.9.4", mac: "v36", date: "29-11-2026", items: [
            "El iPad 2 (app Paisajes) también puede ver los paisajes como Red, no solo como lista: todos colocados como aquí, con sus 3 mejores pasos; tocar lanza, mantener da estrella, morphing u olvidar.",
        ]),
        Entry(id: "0.9.3", mac: "v36", date: "28-11-2026", items: [
            "Lo que ya está entero en el aparato se abre al momento, sin esperar al hub.",
            "TEMAS se ordena por género, BPM, tonalidad, artista o nombre, con filtros de género y BPM.",
        ]),
        Entry(id: "0.9.1", mac: "v36", date: "28-11-2026", items: [
            "Al abrir un tema del hub ya no se pierde ningún clip mientras bajan (antes, a veces faltaba uno y el tema se guardaba como «_v2» sin haberlo cambiado).",
            "Guardar y volver a abrir un mashup de dos platos guarda cada tema con su nombre.",
            "Mando de PAISAJES en el iPad 2: con la app Paisajes del iPad 2 en la misma wifi, ves Siguientes, rastro y todos, y lanzas, pones estrella, morphing u olvidas desde allí (solo en Autónomo).",
        ]),
        Entry(id: "0.9", mac: "v35", date: "28-11-2026", items: [
            "DOS PLATOS: desliza a la izquierda (fuera de los pads) para pasar a la parrilla B y cargar otro tema; suenan a la vez con el reloj de A.",
            "Crossfader A ↔ B, tono de A / de B / intermedio y «Mezcla A·B» con los dos mezcladores.",
            "Guardar la combinación de los dos platos en el hub (mashups/) y volver a abrirla.",
        ]),
        Entry(id: "0.8.6", mac: "v35", date: "27-11-2026", items: [
            "Red: botón Morphing. Tocar un paisaje lo funde con el que suena (crossfade de verdad, los dos clips a la vez); si son muy distintos, pasa por intermedios.",
            "Crossfader A ↔ B abajo, como un DJ: avanza solo al compás o lo mueves con el dedo.",
            "TRAVESÍA: nueva interpolación «Crossfade».",
            "Inicio con tres pestañas: TEMAS (por canción), SESIONES (lo guardado) y MASHUPS.",
            "«Mezclar columnas de 2 temas»: eliges de qué tema sale cada columna; se guarda en el hub en mashups/.",
            "● REC en la barra de arriba (Autónomo): graba lo que suena en WAV, lo guarda en el iPad (Archivos › LoopGrid Pad › Autónomo › Grabaciones) y lo sube al hub (grabaciones/).",
        ]),
        Entry(id: "0.8.5", mac: "v35", date: "27-11-2026", items: [
            "Tamaño de letra regulable en toda la app (80–200 %): botón «Aa» arriba, junto a ? e ⓘ, o en el menú de la sesión. Se recuerda.",
        ]),
        Entry(id: "0.8.4", mac: "v35", date: "27-11-2026", items: [
            "Columnas con colores muy distintos entre vecinas (rojo, celeste, amarillo, violeta, naranja, turquesa, magenta, azul).",
            "Launch Control XL 3: LEDs con el color saturado del todo, también los apagados más visibles.",
            "Launch Control XL 3: los 3 knobs de cada columna, del color de su columna (más vivos cuanto más efecto).",
        ]),
        Entry(id: "0.8.2", mac: "v35", date: "27-11-2026", items: [
            "PAISAJES: los paisajes guardados antes del cambio a FLAC vuelven a lanzarse (se reconoce el sample por su nombre, no por la carpeta).",
            "Red: tocar un paisaje lo lanza, como en Siguientes.",
            "Red: el paisaje que suena parpadea; el elegido se pone en el centro del mapa.",
            "Los paisajes entran al compás siguiente de la canción, aunque la sesión cuantice menos.",
            "«A CLIPS con este» (arriba en PAISAJES y en el menú): vuelve a la parrilla con ese paisaje sonando.",
        ]),
        Entry(id: "0.8", mac: "v35", date: "26-11-2026", items: [
            "Ayuda: botón «?» junto al ⓘ, con 18 temas y letra regulable (A− / A+).",
            "PAISAJES: vuelve la vista Red (3 mejores pasos por paisaje, zoom, foco al tocar) junto a Siguientes y Lineal.",
            "Clips casi iguales: un «≈» naranja en el clip; en su menú, «Cambiar por uno distinto».",
            "Buscar «Parecido por» ritmo, timbre, armonía, dinámica o copia exacta, con 5 deslizadores.",
        ]),
        Entry(id: "0.7.2", mac: "v35", date: "25-11-2026", items: [
            "Hub: la sesión se abre en el acto y sus clips entran según bajan, primero los de la escena 1.",
            "Hub: los samples bajan en FLAC (mismo audio, bit a bit), casi la mitad de bytes y de sitio en el iPad.",
            "PAISAJES más simple: el que suena en el centro y sus 5 mejores siguientes con nota y porqué; tocar uno lo lanza. Mantener pulsado: TRAVESÍA hasta él.",
            "Parrilla centrada: la barra de arriba ya no empuja las columnas a la derecha en modo Autónomo.",
        ]),
        Entry(id: "0.7.1", mac: "v35", date: "25-11-2026", items: [
            "Hub: sincronizar solo baja las sesiones (unos KB); los samples de una sesión bajan al abrirla, y solo los que falten.",
            "Hub: «Liberar espacio» borra los samples bajados que no usa la sesión abierta (siguen en el hub y vuelven al abrirla).",
        ]),
        Entry(id: "0.7", mac: "v35", date: "24-11-2026", items: [
            "Red de PAISAJES: zoom con dos dedos, nodos que se colocan solos sin solaparse, vistas Lineal / Red / Tiempo × energía / Círculo y color de rojo a azul por orden (como PyMOL) o por nota.",
            "Tocar un paisaje lo enfoca con sus vecinos; lanzar, «Desde aquí» y «Hasta aquí» en la barra de foco.",
            "TRAVESÍA: de un paisaje a otro por el camino más suave (paisajes intermedios si hacen falta), con intensidad, velocidad e interpolación (fundido, filtro, corte, pista a pista). El paso más duro sale con ‡.",
            "SEGUIR: escucha por el micro la música de alrededor, saca su tempo y su «uno» y LoopGrid entra a su ritmo sin seguirse a sí mismo.",
            "Almacén en el VPS: bajar y subir canciones, sesiones y samples (modo Autónomo).",
            "Buscar en la librería con una frase normal («bajo oscuro a 120 sin voz») y mapa de red por columna.",
        ]),
        Entry(id: "0.6", mac: "v34", date: "23-11-2026", items: [
            "Pestaña PAISAJES: cada combinación que suena 4 compases se guarda como miniatura; vista lineal o en red, con nota 0-100 y el porqué de cada transición. Tocar un paisaje lo lanza.",
            "«¿Y ahora?» explica por qué propone cada camino (qué falta o sobra, energía, tonalidad, parecido, estrellas).",
            "Barra de arriba compacta si no cabe y margen para las esquinas redondeadas de la pantalla.",
        ]),
        Entry(id: "0.5", mac: "v33", date: "15-11-2026", items: [
            "Pestaña SCRATCH junto a CLIPS y PADS.",
            "Modo claro u oscuro, el que tenga el iPad en ese momento.",
            "Botón ⓘ: versión, cuándo se compiló y estos cambios.",
            "Barra de arriba más corta para que quepa entera en el iPad de 11\" (la tonalidad va en un solo botón, «D menor»).",
        ]),
        Entry(id: "0.4", mac: "v33", date: "14-11-2026", items: [
            "SELEC: marcar varios clips y lanzarlos, pararlos, variarlos o moverles un efecto a la vez.",
            "SCRATCH: la onda como un disco, corte tipo crossfader y vuelta a tempo al soltar.",
            "AUTO: LoopGrid toca solo; más/menos intensidad, quieto, cambia ya, drop, break y estrellas que aprende.",
            "«¿Y ahora?»: dos o tres caminos para seguir, con samples parecidos de la librería.",
            "PADS: ARMAR y TROCEAR un clip por sus golpes, y 29 lecciones con tempo que sube, dedos, lluvia y progreso.",
        ]),
        Entry(id: "0.3", mac: "v32", date: "7-11-2026", items: [
            "Página PADS (finger drumming): bancos de los Drum Racks de Ableton, grabar con cuantización y swing, REPEAT, NOTAS con escalas, trocear un clip y 9 lecciones.",
        ]),
        Entry(id: "0.2", mac: "v24–v30", date: "1-11-2026", items: [
            "STUTTER: mantener pads repite el trozo (1/2 a 1/32) y modos reverse, tape stop, half-time, gate y reordenar.",
            "Efectos: ⏻ para apagar sin perder el mando y Pad 2D con dos efectos.",
            "Forma de onda en cada clip y «ordenar siempre por densidad».",
            "Launch Control XL 3 enchufado al iPad en Autónomo; caché de clips que se limpia sola.",
        ]),
        Entry(id: "0.1", mac: "v12–v23", date: "25-10-2026", items: [
            "Mando del Mac tipo Push: parrilla, mezclador, escenas, tempo y tonalidad.",
            "Conexión por cable USB (latencia de 2 ms) con vuelta a la wifi.",
            "Panel de efectos (15 por pista) y colores iguales que en el Mac.",
            "Modo Autónomo: copia las sesiones del Mac y las toca sin él.",
        ]),
    ]
}
