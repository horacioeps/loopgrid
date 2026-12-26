import Foundation

/// Qué trae cada versión, a grandes rasgos, para el botón ⓘ de las apps (de momento, el iPad).
/// Al subir la versión en `ipad/project.yml`, añadir arriba su entrada.
public enum ReleaseNotes {
    public struct Entry: Identifiable, Sendable {
        /// Versión de la app del iPad ("0.5").
        public let id: String
        /// Versión de LoopGrid en el Mac con la que salió (mismo núcleo).
        public let mac: String
        /// «dd-mm-aaaa hh:mm», hora de España. En lo del Mac la pone `scripts/build-app.sh` al compilar.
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
        Entry(id: "v57", mac: "v57", date: "26-12-2026 11:25", items: [
            "Las miniaturas de PAISAJES son ahora la parrilla en pequeño: cada clip en su columna y su fila, en verde los que suenan y apagados los demás. La grande lleva los nombres.",
        ]),
        Entry(id: "v56", mac: "v56", date: "26-12-2026 11:01", items: [
            "Las canciones con menos de 4 paisajes tuyos también reciben los preparados: se añaden detrás y los tuyos se quedan.",
        ]),
        Entry(id: "v55", mac: "v55", date: "26-12-2026 10:57", items: [
            "PAISAJES ya hechos: al abrir una canción por primera vez trae de 6 a 12, con su nombre: Intro, Estrofa, Estribillo (y sus versiones suaves), Calma, Groove, Melódico y Con voz.",
            "También vienen los pasos entre ellos, con su nota: puedes ir de uno a otro con Morphing o con TRAVESÍA sin haber tocado nada antes.",
            "Las canciones que ya tenían paisajes tuyos se quedan como estaban.",
            "LOOP en PADS (⇧G): mantén un pad y su sonido se repite entero, de principio a fin, hasta que sueltes. Con los trozos de un clip ya viene encendido.",
        ]),
        Entry(id: "v54", mac: "v54", date: "26-12-2026 10:16", items: [
            "Fila de Filtros encima de la parrilla. Al de compases (⌃0) se suman Intensidad (⌃'): suave, media o fuerte; y Parte (⌃¡): estrofa, estribillo… Se combinan, dice cuántos clips quedan y ⌃⌫ los quita todos.",
            "Auriculares (⌃Ñ): elige una salida para los altavoces y otra para los auriculares. De serie, las dos son la del Mac.",
            "Una columna entera a los auriculares: el botón de auriculares junto a M, S y FX. Deja de salir por los altavoces.",
            "Escuchar un clip antes de lanzarlo: pasa el ratón por él y pulsa sus auriculares. Va a compás y no toca lo que suena. Si son Bluetooth, los altavoces esperan para que todo llegue a la vez.",
        ]),
        Entry(id: "v53", mac: "v53", date: "26-12-2026 09:52", items: [
            "Barra de avance en cada clip: se llena mientras suena, con una rayita por compás. Al lado del tempo pone por qué tiempo va, cuántos quedan y qué vuelta es: «5/16 · quedan 12 · vuelta 2».",
            "Lo que espera a su compás dice cuánto falta («entra en 3»), y lo que va a ser sustituido, también («sale en 3»).",
            "Filtro por compases (⌃0), encima de la parrilla: elige 1, 2 o 4 y los demás clips se apagan. Las escenas, las partes y AUTO usan solo los que quedan.",
        ]),
        Entry(id: "v52", mac: "v52", date: "26-12-2026 09:27", items: [
            "Clips ordenados de verdad: en cada columna, arriba lo más suave y abajo lo más fuerte y lleno. Antes solo contaban los golpes, y mal. Ahora cuenta también lo fuerte que se oye.",
            "MANUAL (⌘7): el libro del programa, con índice y buscador. Cada globo de ayuda lleva abajo un enlace a su apartado; esc vuelve a donde estabas.",
            "Ajustes (el engranaje, ⌥< o ⌘,): cuántos segundos tarda en salir la ayuda (de 1 a 30), el tamaño de la letra, las teclas pintadas y el orden de los clips.",
            "Ayuda también en los letreros y medidores, no solo en los botones.",
            "Real o clon, más claro: la etiqueta del clip dice REAL o CLON, y su menú (↓ y su tecla) enseña los cuatro, cuál suena, cómo se llama cada fichero y cuánto se parece.",
            "Abrir una canción ordenada ya no la marca como «editada».",
        ]),
        Entry(id: "v51", mac: "v51", date: "26-12-2026 08:57", items: [
            "Loops distintos de verdad: abre «demo-song (v6)». En cada columna ya no salen ocho casi iguales. Cuando la canción no da más, el mismo loop va tocado de otra manera y el nombre lo dice: Lento, Solo platos, Sin graves…",
            "CONEXIONES (⌘6): un mapa de lo que hay conectado a este Mac: iPad, iPhone, tableta, Launch Control, Claude, altavoces y servidor. De cada uno, la versión, si va por cable, wifi o Bluetooth, el protocolo y lo que tarda.",
            "Nombres más cortos en los clips: sin el de la canción delante, que ya sale arriba.",
        ]),
        Entry(id: "v50", mac: "v50", date: "26-12-2026 08:12", items: [
            "La lista de cambios y NOVEDADES dicen también la hora de cada versión.",
        ]),
        Entry(id: "v49", mac: "v49", date: "26-12-2026 08:04", items: [
            "Real o imitado en el mismo clip: abre «demo-song (v4)» y pulsa la etiqueta REAL de una batería o un bajo. Pasa a CASI, PAREC. y LIBRE sin perder el compás. Encima de la parrilla (⇧0), todas a la vez.",
            "Plato C de fondo: ⇧' y elige una canción. Suena por debajo solo con su batería. «▶ ritmo» lanza el siguiente loop y «Entra sola» la hace entrar cuando falta batería.",
            "Red entre canciones: pon C o D «En la red» y en vez del crossfader sale un triángulo. Arrastra el punto: en una letra suena una, en una línea dos y dentro las tres. También se mueve sola.",
            "Tableta como mando: el botón de la tableta, arriba a la derecha (⇧<), da una dirección y un código para el iPad 2 o cualquier otra. Lanza clips, toca teclas con la escala iluminada y pads, y mezcla.",
            "Con varios platos, los picos de una canción que suena sola ya no se redondean dos veces.",
        ]),
        Entry(id: "v48", mac: "v48", date: "26-12-2026 00:44", items: [
            "A | B en todas las páginas: con dos canciones cargadas, la que enciendas arriba (⇧← A, ⇧→ B) es la que manejas en CLIPS, PADS, SCRATCH, PAISAJES, SELEC y «¿Y ahora?». Cada una con sus paisajes. La otra sigue sonando.",
            "Crossfader solo: con dos canciones, ⇧⏎ y se mueve él al compás. Cinco maneras: Vaivén, Por turnos, Al azar, Cortes y Que escuche (mira qué suena en cada una y decide). Cada 1, 2, 4, 8 o 16 compases.",
            "Ayuda en todo, no solo en los botones: paisajes, líneas y números de la Red, casillas del patrón, columnas, medidores…",
            "Más limpio al reproducir: un loop a su propio tempo y sin transponer ya no pasa por el estirador, y los agudos no se apagan al ajustar.",
            "Canciones nuevas con un separador mucho mejor (BS-RoFormer SW): compara «demo-song (v2)» con la (v1).",
            "Botón «Ayuda: sí / no» arriba a la derecha (⇧º) para encender o apagar los globos.",
        ]),
        Entry(id: "v47", mac: "v47", date: "25-12-2026 23:59", items: [
            "Ayuda en cada botón: deja el ratón 3 segundos encima y sale un globo que dice para qué sirve. Se va al mover el ratón fuera, al pulsar o con cualquier tecla.",
        ]),
        Entry(id: "v46", mac: "v46", date: "25-12-2026 12:25", items: [
            "Compartir con un enlace: en ⌥P, E (vídeo) o R (audio) sube el trozo a tu servidor y copia el enlace. Dura 30 días y se retira con ⌫.",
            "Versión a la vista: arriba a la derecha, el número de versión y la fecha y hora de compilación.",
            "Arreglado: al parar todo y lanzar enseguida un paisaje, faltaba el clip que estuviera sonando antes.",
        ]),
        Entry(id: "v45", mac: "v45", date: "25-12-2026 12:01", items: [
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
        Entry(id: "v44", mac: "v44", date: "25-12-2026 11:04", items: [
            "Barra de arriba ordenada: todos los botones del mismo alto y cada tecla en su fila, debajo de su control, sin taparlo.",
            "Botón «Atajos» (º): muestra u oculta de golpe las teclas pintadas en toda la ventana. También en el menú Ver.",
        ]),
        Entry(id: "v43", mac: "v43", date: "18-12-2026 22:48", items: [
            "El Launch Control enchufado al Mac maneja el iPad en Autónomo, por el cable USB o la wifi. Panel «Mac + iPad» (⇧Ñ): automático, este Mac o el iPad; y el plato que se ve, el A o el B.",
            "En el aparato: Shift + Mute/Select cambia entre el Mac y el iPad; Shift + Track ‹ ›, plato A o B. Al cambiar, los faders esperan a pasar por el volumen de cada pista: nada da saltos.",
            "JUNTOS: el mismo tema en el Mac y en el iPad, en el mismo compás. Suena uno (se elige cuál) y se toca desde cualquiera de los dos.",
        ]),
        Entry(id: "v41", mac: "v41", date: "07-12-2026 06:32", items: [
            "DOS PLATOS en el Mac, como en el iPad: otro tema en el plato B, sonando a la vez que el A, a su tempo y en su compás.",
            "Abajo, PLATOS: A y B (⇧← ⇧→ cambian el que se ve en la parrilla y el mezclador), el crossfader (⌥← ⌥→, ⌥↓ al centro), la curva (⌥↑) y la tonalidad: de A, de B o intermedia (⇧↑).",
            "⇧↓: cargar un tema en el B, guardar el mashup de los dos platos (Música › LoopGrid › Mashups) o abrir uno; espacio para los dos.",
        ]),
        Entry(id: "v40", mac: "v40", date: "07-12-2026 06:23", items: [
            "Teclado en todas partes, con la tecla pintada en cada control: PADS, SCRATCH, PAISAJES, SELEC y el menú de un clip.",
            "PADS: 5 banco, 6 BATERÍA/NOTAS, T REC, Y metrónomo, U cuantizar, I O swing, G REPEAT, J deshacer, K ×2, L borrar pad, B lecciones…; ⌥ + flechas y ⌥⏎ para el patrón.",
            "SCRATCH: 1-8 la pista, Q W E R zoom, F CORTE y H J K el disco (parado, atrás, adelante) mientras se mantienen.",
            "PAISAJES: V vista, 1-5 los siguientes, ↑ ↓ marcar, L lanzar, S estrella, T TRAVESÍA; en TRAVESÍA y MORPHING, todo su panel y el crossfader (, .).",
            "⇥ SELEC con el teclado (la tecla de un clip lo marca) y ↓ el menú de un clip (lo del clic derecho, con letras).",
        ]),
        Entry(id: "v39", mac: "v39", date: "07-12-2026 05:39", items: [
            "Efectos, tono, cuantizar y sesión salen encima de la ventana con sus teclas pintadas dentro; mientras están abiertos, el teclado es suyo y esc los cierra.",
            "Efectos: cada hueco es una fila del teclado (1… / Q… / A…): encender, knob − y + (de 5 en 5; mantenida, sigue), efecto anterior y siguiente, quitar.",
            "Tono: las 12 notas en la fila de los números (1 = C … ¡ = B). Cuantizar: 1-5. Sesión: N, A, G, C, D, S, F, E, y ↑ ↓ ⏎ para abrir una guardada.",
            "«¿Y ahora?»: ⌥9 ⌥O ⌥L eligen las tarjetas y ⌥. pide otras.",
        ]),
        Entry(id: "v38", mac: "v38", date: "06-12-2026 23:25", items: [
            "Tamaño de la letra: A− / A+ arriba a la derecha (o ⌘− / ⌘+, ⌘0 para el 100 %), del 80 % al 200 %. Crece todo: clips, mezclador, botones y las teclas pintadas.",
            "Con la letra grande, la barra de arriba pasa a dos filas para que la ventana quepa en la pantalla.",
        ]),
        Entry(id: "v37", mac: "v37", date: "06-12-2026 23:08", items: [
            "Teclado: cada control lleva su tecla pintada encima (º las enseña u oculta).",
            "1-8 / Q-I / A-K / Z-, lanzan los clips de las escenas 1-4 (una columna de teclas = una pista) y 9 O L . las escenas; con ⇧, las 5-8.",
            "⌥ + el mismo bloque: parar pista, mute, solo y efectos. ⌃: volumen y los botones de AUTO.",
            "⏎ play, espacio parar, ← → página, + − BPM, ' ¡ tono, ç mayor/menor, ` cuantizar, 0 AUTO, P ¿Y ahora?, Ñ ARMAR, ´ TROCEAR, < esta ventana.",
        ]),
        Entry(id: "v36", mac: "v36", date: "28-11-2026 16:03", items: [
            "Se ve en claro u oscuro, como tengas el Mac.",
            "Botón ⓘ arriba a la derecha: versión y qué trae cada versión.",
        ]),
    ]

    public static let pad: [Entry] = [
        Entry(id: "0.9.6", mac: "v51", date: "26-12-2026", items: [
            "El Mac enseña en CONEXIONES este aparato con su versión, su sistema y lo que tarda la conexión.",
            "Columnas ordenadas por intensidad: arriba lo más suave, abajo lo más fuerte y lleno.",
        ]),
        Entry(id: "0.9.5", mac: "v43", date: "18-12-2026 22:36", items: [
            "El Launch Control enchufado al Mac maneja también este aparato en Autónomo, por el cable USB o la wifi. Y al revés: enchufado aquí, puede manejar el Mac.",
            "JUNTOS: el mismo tema aquí y en el Mac, en el mismo compás. Suena uno (se elige cuál) y se toca desde cualquiera de los dos.",
            "Todo en «Mac y Launch Control»: toca el botón del Mac, arriba a la derecha, junto a «?», o el menú de la sesión.",
            "«?», «Aa» y ⓘ pasan a la tira de los platos: en un iPad de 11\" quedaban fuera de la pantalla.",
        ]),
        Entry(id: "0.9.4", mac: "v36", date: "29-11-2026 11:40", items: [
            "El iPad 2 (app Paisajes) también puede ver los paisajes como Red, no solo como lista: todos colocados como aquí, con sus 3 mejores pasos; tocar lanza, mantener da estrella, morphing u olvidar.",
        ]),
        Entry(id: "0.9.3", mac: "v36", date: "28-11-2026 23:25", items: [
            "Lo que ya está entero en el aparato se abre al momento, sin esperar al hub.",
            "TEMAS se ordena por género, BPM, tonalidad, artista o nombre, con filtros de género y BPM.",
        ]),
        Entry(id: "0.9.1", mac: "v36", date: "28-11-2026 16:16", items: [
            "Al abrir un tema del hub ya no se pierde ningún clip mientras bajan (antes, a veces faltaba uno y el tema se guardaba como «_v2» sin haberlo cambiado).",
            "Guardar y volver a abrir un mashup de dos platos guarda cada tema con su nombre.",
            "Mando de PAISAJES en el iPad 2: con la app Paisajes del iPad 2 en la misma wifi, ves Siguientes, rastro y todos, y lanzas, pones estrella, morphing u olvidas desde allí (solo en Autónomo).",
        ]),
        Entry(id: "0.9", mac: "v35", date: "28-11-2026 16:16", items: [
            "DOS PLATOS: desliza a la izquierda (fuera de los pads) para pasar a la parrilla B y cargar otro tema; suenan a la vez con el reloj de A.",
            "Crossfader A ↔ B, tono de A / de B / intermedio y «Mezcla A·B» con los dos mezcladores.",
            "Guardar la combinación de los dos platos en el hub (mashups/) y volver a abrirla.",
        ]),
        Entry(id: "0.8.6", mac: "v35", date: "27-11-2026 23:11", items: [
            "Red: botón Morphing. Tocar un paisaje lo funde con el que suena (crossfade de verdad, los dos clips a la vez); si son muy distintos, pasa por intermedios.",
            "Crossfader A ↔ B abajo, como un DJ: avanza solo al compás o lo mueves con el dedo.",
            "TRAVESÍA: nueva interpolación «Crossfade».",
            "Inicio con tres pestañas: TEMAS (por canción), SESIONES (lo guardado) y MASHUPS.",
            "«Mezclar columnas de 2 temas»: eliges de qué tema sale cada columna; se guarda en el hub en mashups/.",
            "● REC en la barra de arriba (Autónomo): graba lo que suena en WAV, lo guarda en el iPad (Archivos › LoopGrid Pad › Autónomo › Grabaciones) y lo sube al hub (grabaciones/).",
        ]),
        Entry(id: "0.8.5", mac: "v35", date: "27-11-2026 23:07", items: [
            "Tamaño de letra regulable en toda la app (80–200 %): botón «Aa» arriba, junto a ? e ⓘ, o en el menú de la sesión. Se recuerda.",
        ]),
        Entry(id: "0.8.4", mac: "v35", date: "27-11-2026 23:02", items: [
            "Columnas con colores muy distintos entre vecinas (rojo, celeste, amarillo, violeta, naranja, turquesa, magenta, azul).",
            "Launch Control XL 3: LEDs con el color saturado del todo, también los apagados más visibles.",
            "Launch Control XL 3: los 3 knobs de cada columna, del color de su columna (más vivos cuanto más efecto).",
        ]),
        Entry(id: "0.8.2", mac: "v35", date: "27-11-2026 22:31", items: [
            "PAISAJES: los paisajes guardados antes del cambio a FLAC vuelven a lanzarse (se reconoce el sample por su nombre, no por la carpeta).",
            "Red: tocar un paisaje lo lanza, como en Siguientes.",
            "Red: el paisaje que suena parpadea; el elegido se pone en el centro del mapa.",
            "Los paisajes entran al compás siguiente de la canción, aunque la sesión cuantice menos.",
            "«A CLIPS con este» (arriba en PAISAJES y en el menú): vuelve a la parrilla con ese paisaje sonando.",
        ]),
        Entry(id: "0.8", mac: "v35", date: "25-11-2026 23:44", items: [
            "Ayuda: botón «?» junto al ⓘ, con 18 temas y letra regulable (A− / A+).",
            "PAISAJES: vuelve la vista Red (3 mejores pasos por paisaje, zoom, foco al tocar) junto a Siguientes y Lineal.",
            "Clips casi iguales: un «≈» naranja en el clip; en su menú, «Cambiar por uno distinto».",
            "Buscar «Parecido por» ritmo, timbre, armonía, dinámica o copia exacta, con 5 deslizadores.",
        ]),
        Entry(id: "0.7.2", mac: "v35", date: "25-11-2026 21:06", items: [
            "Hub: la sesión se abre en el acto y sus clips entran según bajan, primero los de la escena 1.",
            "Hub: los samples bajan en FLAC (mismo audio, bit a bit), casi la mitad de bytes y de sitio en el iPad.",
            "PAISAJES más simple: el que suena en el centro y sus 5 mejores siguientes con nota y porqué; tocar uno lo lanza. Mantener pulsado: TRAVESÍA hasta él.",
            "Parrilla centrada: la barra de arriba ya no empuja las columnas a la derecha en modo Autónomo.",
        ]),
        Entry(id: "0.7.1", mac: "v35", date: "25-11-2026 19:54", items: [
            "Hub: sincronizar solo baja las sesiones (unos KB); los samples de una sesión bajan al abrirla, y solo los que falten.",
            "Hub: «Liberar espacio» borra los samples bajados que no usa la sesión abierta (siguen en el hub y vuelven al abrirla).",
        ]),
        Entry(id: "0.7", mac: "v35", date: "24-11-2026 00:29", items: [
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
        Entry(id: "0.5", mac: "v33", date: "15-11-2026 10:20", items: [
            "Pestaña SCRATCH junto a CLIPS y PADS.",
            "Modo claro u oscuro, el que tenga el iPad en ese momento.",
            "Botón ⓘ: versión, cuándo se compiló y estos cambios.",
            "Barra de arriba más corta para que quepa entera en el iPad de 11\" (la tonalidad va en un solo botón, «D menor»).",
        ]),
        Entry(id: "0.4", mac: "v33", date: "14-11-2026 23:35", items: [
            "SELEC: marcar varios clips y lanzarlos, pararlos, variarlos o moverles un efecto a la vez.",
            "SCRATCH: la onda como un disco, corte tipo crossfader y vuelta a tempo al soltar.",
            "AUTO: LoopGrid toca solo; más/menos intensidad, quieto, cambia ya, drop, break y estrellas que aprende.",
            "«¿Y ahora?»: dos o tres caminos para seguir, con samples parecidos de la librería.",
            "PADS: ARMAR y TROCEAR un clip por sus golpes, y 29 lecciones con tempo que sube, dedos, lluvia y progreso.",
        ]),
        Entry(id: "0.3", mac: "v32", date: "07-11-2026 20:19", items: [
            "Página PADS (finger drumming): bancos de los Drum Racks de Ableton, grabar con cuantización y swing, REPEAT, NOTAS con escalas, trocear un clip y 9 lecciones.",
        ]),
        Entry(id: "0.2", mac: "v24–v30", date: "01-11-2026 22:16", items: [
            "STUTTER: mantener pads repite el trozo (1/2 a 1/32) y modos reverse, tape stop, half-time, gate y reordenar.",
            "Efectos: ⏻ para apagar sin perder el mando y Pad 2D con dos efectos.",
            "Forma de onda en cada clip y «ordenar siempre por densidad».",
            "Launch Control XL 3 enchufado al iPad en Autónomo; caché de clips que se limpia sola.",
        ]),
        Entry(id: "0.1", mac: "v12–v23", date: "25-10-2026 22:50", items: [
            "Mando del Mac tipo Push: parrilla, mezclador, escenas, tempo y tonalidad.",
            "Conexión por cable USB (latencia de 2 ms) con vuelta a la wifi.",
            "Panel de efectos (15 por pista) y colores iguales que en el Mac.",
            "Modo Autónomo: copia las sesiones del Mac y las toca sin él.",
        ]),
    ]
}
