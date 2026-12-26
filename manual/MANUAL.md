# El libro de LoopGrid

LoopGrid es un programa para tocar música con trozos que se repiten (loops). Este libro lo explica entero y despacio. No hace falta leerlo seguido: cada globo de ayuda lleva a su apartado.

A la izquierda está el índice. Con ↑ y ↓ pasas de un apartado a otro, con F buscas una palabra y con esc vuelves a donde estabas.

## Empezar {#empezar}

LoopGrid es una parrilla de 8 columnas por 8 filas. Cada columna es una **pista** (la batería, el bajo, la voz…). Cada casilla es un **clip**: un trozo de audio que se repite. En cada pista suena un solo clip a la vez.

Tú eliges qué clips suenan juntos. LoopGrid se ocupa de lo difícil: que todos vayan al mismo tempo, en el mismo tono y que entren justo a compás.

### Tu primera canción en un minuto {#primeros-pasos}

1. Pulsa el nombre de la sesión, arriba a la izquierda, y abre una canción de la lista.
2. Espera a que los clips tengan color. Ya están listos.
3. Haz clic en un clip de la batería. Entra en el siguiente compás y se pone verde.
4. Haz clic en uno del bajo, y luego en otro de otra columna. Se suman.
5. Haz clic en otro clip de la batería: sustituye al que sonaba.
6. Pulsa el espacio para pararlo todo.

Con eso ya se puede tocar un tema entero. Lo demás son maneras de hacerlo mejor o más rápido.

### Palabras que usa este libro {#palabras}

| Palabra | Qué es |
|---|---|
| Clip o loop | Un trozo de audio que se repite sin que se note el corte |
| Pista | Una columna. Suele ser un instrumento |
| Escena | Una fila. Sus clips se pueden lanzar todos a la vez |
| Sesión | La parrilla entera guardada: clips, volúmenes, efectos, tempo y tono |
| Compás | Cuatro tiempos. Casi todo entra al empezar un compás |
| Tempo o BPM | Lo rápido que va la música, en pulsaciones por minuto |
| Plato | Una canción cargada. Puede haber hasta cuatro a la vez |
| Paisaje | Una foto de lo que sonaba: qué clip había en cada pista |
| Clon | Una copia de un clip, tocada de nuevo por el ordenador |

## La ventana {#ventana}

Arriba está la barra: la sesión, las páginas, el transporte, el tempo, el tono y los botones generales. En medio, la página que hayas elegido. Abajo, en CLIPS, el mezclador y los platos.

### Las páginas {#paginas}

| Página | Tecla | Para qué |
|---|---|---|
| CLIPS | ⌘1 | La parrilla y el mezclador. Es donde se toca |
| PADS | ⌘2 | Tocar la batería con los dedos, grabar patrones y aprender |
| SCRATCH | ⌘3 | Mover un clip como un disco |
| PAISAJES | ⌘4 | Combinaciones ya hechas de cada canción, las que has tocado y otras nuevas |
| NOVEDADES | ⌘5 | Qué trae cada versión, con casillas para tachar lo probado |
| CONEXIONES | ⌘6 | Un mapa de lo que hay conectado |
| MANUAL | ⌘7 | Este libro |

También se pasa de una a otra con ← y →. Cambiar de página no para la música.

### Los globos de ayuda {#ayuda}

Deja el ratón quieto encima de cualquier cosa, sea un botón o solo un letrero o un número. A los 3 segundos sale un globo que dice qué es.

Abajo del globo hay un enlace: **Leer más en el manual**. Mueve el ratón hasta él y pulsa. Se abre este libro por el apartado que toca. Con esc vuelves a donde estabas.

- El globo se va al apartar el ratón, al pulsar, al girar la rueda o con cualquier tecla.
- **Ayuda: sí / no**, arriba a la derecha (⇧º), los apaga y los enciende.
- Los segundos de espera se cambian en Ajustes, de 1 a 30.

### Ajustes {#ajustes}

El engranaje de arriba a la derecha (⌥< o ⌘,).

| Ajuste | Qué cambia |
|---|---|
| Globos de ayuda | Encendidos o apagados |
| Salen al dejar el ratón quieto | Los segundos de espera, de 1 a 30. De serie, 3 |
| Tamaño de la letra | Del 80 % al 200 %. También ⌘+ y ⌘−; ⌘0 vuelve al 100 % |
| Teclas pintadas | Si cada control enseña su tecla |
| Clips de suave a intenso | Si las columnas de esta canción se ordenan solas |

Todo se recuerda al cerrar. El orden de los clips se guarda con cada sesión; lo demás vale para todas.

### El teclado {#teclado}

Casi todo se puede hacer sin ratón. La tecla de cada control va pintada encima de él. Con º (o el botón «Atajos») las escondes o las enseñas todas de golpe.

El bloque de letras copia la parrilla: cada columna de teclas es una pista.

```
1 2 3 4 5 6 7 8 | 9     escenas 1 a 4 y, a la derecha, la escena entera
Q W E R T Y U I | O     con ⇧, las escenas 5 a 8
A S D F G H J K | L
Z X C V B N M , | .
```

| Teclas | Qué hacen |
|---|---|
| ⏎ y espacio | Poner en marcha y parar todo |
| + y − | Un BPM más o menos |
| ' y ¡ | Bajar o subir el tono |
| ç | Mayor o menor |
| 0 | AUTO |
| P | ¿Y ahora? |
| ↓ y la tecla de un clip | El menú de ese clip |
| ⌥ y el bloque | Por filas: parar la pista, mute, solo y efectos |
| ⌃ y las filas Q y A | Subir y bajar el volumen de cada pista |

Mientras hay un panel abierto, el teclado es suyo: sus teclas van pintadas dentro y esc lo cierra. Mientras escribes en un campo, las teclas son del campo.

### Sesiones {#sesiones}

Una sesión es la parrilla guardada. El botón con el nombre, arriba a la izquierda, abre su panel: empezar una nueva, abrir, guardar, guardar con otro nombre y la lista de las guardadas.

- Se guardan en `Música/LoopGrid/Sesiones`. Lo que aparezca en esa carpeta sale en la lista al momento.
- Una sesión no lleva el audio dentro: apunta a los ficheros. Si mueves un fichero de sitio, su casilla no se podrá cargar.
- Si hay cambios sin guardar, el título dice «editada» y LoopGrid pregunta antes de cambiar de sesión.
- Además, lo que tienes abierto se recuerda solo: al volver a abrir LoopGrid sale como estaba.

Si el nombre lleva «(v2)», «(v3)»…, son versiones de la misma canción. La más alta es la más nueva.

## La parrilla {#clips}

Cada casilla dice el nombre del clip, su forma de onda y, debajo, cuánto dura, su tempo y su tono.

| Cómo se ve | Qué significa |
|---|---|
| Color de la pista | Listo para sonar |
| Verde | Suena |
| Borde naranja | Está esperando a su compás |
| Color pálido | Todavía se está cargando |
| Rojo | No se pudo cargar |
| Gris | Casilla vacía |
| ≈ | Se parece mucho a otro de su columna |
| REAL o CLON | Qué versión suena: la de la canción o una copia |

El globo de un clip enseña, en pequeño, lo que LoopGrid ha medido en él y lo que le ha hecho para que encaje.

### Por dónde va cada clip {#avance}

Cada clip tiene abajo una **barra de avance**. Las rayitas parten el clip en compases, o en tiempos si solo dura un compás. Así ves lo largo que es aunque esté parado.

| Estado | La barra | El texto |
|---|---|---|
| Parado | Vacía, solo con las rayitas | Lo de siempre: tempo, tono y compases |
| Suena | Se llena y vuelve a empezar en cada vuelta | «5/16 · quedan 12 · vuelta 2» |
| Espera a su compás | Se llena de naranja hasta que entra | «entra en 3» |
| Suena, pero otro lo va a sustituir | Sigue igual | «5/16 · sale en 3» |

- **5/16**: suena el tiempo 5 de los 16 que tiene.
- **Quedan 12**: tiempos que faltan para acabar la vuelta, contando el que suena. Cuatro tiempos son un compás.
- **Vuelta 2**: veces que ha empezado desde que lo lanzaste.

Si la columna es estrecha, el final del texto se corta. En el globo de la barra tienes la duración en compases y en segundos.

### Filtrar los clips {#filtro}

La fila **Filtros**, encima de la parrilla, deja a mano solo los clips que quieras. Puedes elegir antes de darle al play o con la música en marcha.

| Filtro | Qué deja | Tecla |
|---|---|---|
| **Compases** | Los loops de ese largo: 1, 2, 4… Salen los que hay en la canción | ⌃0 |
| **Intensidad** | Lo suave, lo medio o lo fuerte de cada columna | ⌃' |
| **Parte** | Lo que sale de esa parte de la canción: estrofa, estribillo… | ⌃¡ |
| **Quitar** | Todos otra vez | ⌃⌫ |

Los filtros **se suman**: 2 compases + Suave deja los clips que cumplen las dos cosas. A la derecha pone cuántos quedan.

- Los demás clips se ven **apagados**, sin moverse de sitio: cada uno conserva su tecla. Un clic en uno apagado lo lanza igual.
- **Las escenas** lanzan en cada columna el clip de esa fila. Si no pasa el filtro, el más cercano que sí pase. Si la columna no tiene ninguno, calla.
- **AUTO** elige solo entre los que quedan, desde la frase siguiente.
- **Los botones de las partes** respetan los compases y la intensidad.
- PAISAJES, «¿Y ahora?» y las secuencias de columna no miran los filtros.

La intensidad se compara **dentro de cada columna**, en tres tercios: así todas las pistas tienen algo suave y algo fuerte. En Parte, los clips de librería se apagan, porque no salen de la canción.

Los filtros no se guardan con la canción.

### Cargar un audio {#cargar}

Haz clic en una casilla vacía y elige un fichero, o arrástralo desde el Finder. Si arrastras varios, se colocan hacia abajo.

LoopGrid lo escucha y decide:

- Si dura más de 1,6 segundos, es un **loop**: mide su tempo y su tono y lo ajusta a los de la sesión. Si el nombre del fichero trae los BPM o el tono y cuadra, se fía del nombre.
- Si dura menos, es un **golpe suelto** (one-shot): suena una vez, afinado a la tónica.
- Si es percusión, nunca le cambia el tono.

Si se equivoca, corrígelo en el menú del clip, en «Tipo».

### Lanzar y parar {#lanzar}

- **Clic en un clip**: entra en el siguiente compás y sustituye al que suene en su pista.
- **⏎ o ▶**: pone en marcha el compás. Lanzar un clip con todo parado también lo pone.
- **■ debajo de una pista**: para solo esa.
- **Espacio o ■ de arriba**: para todo, los dos platos incluidos.

Un clip que entra tarde no estropea nada: espera al siguiente compás. Ese momento se elige en Cuantizar.

### Escenas {#escenas}

Una escena es una fila. El ▶ con número, a la derecha, lanza toda la fila a la vez. Las casillas vacías de esa fila paran su pista.

Con las columnas ordenadas de suave a intenso, las escenas de arriba son las más tranquilas y las de abajo, las más llenas.

### El orden de los clips {#orden}

En cada columna, los clips van **de menos a más intensidad**: arriba el más suave, abajo el más fuerte y lleno. Así, bajar por la columna es subir la música.

La intensidad junta dos cosas:

- **Lo fuerte que se oye.** Se mide como en la radio (en LUFS), que imita al oído: los graves muy bajos cuentan menos que las voces y las cajas.
- **Lo lleno que va.** Cuántas notas o golpes tiene por tiempo. El doble de notas suma unos 2 decibelios.

Antes solo contaban los golpes. Por eso unos platos flojos, que dan muchos, acababan abajo del todo.

- En las canciones que prepara LoopGrid, el orden es automático.
- Se enciende y se apaga en Ajustes («Clips de cada columna, de suave a intenso») o en el panel de sesión (S).
- Para ordenar una sola vez: clic derecho en el nombre de una pista, o D en el panel de sesión para todas.
- Lo que suena no se corta: cambia de casilla y sigue.
- Un clon se coloca donde está su original, suene cual suene.

El número está en el globo de cada clip: «Intensidad: nivel … LUFS y … notas por tiempo». Un nivel de −14 es más fuerte que uno de −20.

### El menú de un clip {#menu-clip}

Clic derecho en el clip, o ↓ y su tecla. En el panel del teclado están:

| Opción | Qué hace |
|---|---|
| Cargar sample | Cambia el audio de la casilla |
| Scratch | Lo abre en la página SCRATCH |
| Fundir | Pasa poco a poco de lo que suena en la columna a este |
| Secuencias | Varios clips de la columna, uno detrás de otro |
| Real o clon | Qué suena y cuáles hay, con el nombre de cada fichero |
| Tono en la escala | Lo sube o lo baja por grados, sin que desafine |
| Tipo | Loop, golpe suelto o que lo decida LoopGrid |
| Ajustar tono | Si se transpone para casar con la sesión |
| Armar | Lo prepara para trocearlo en los pads |
| SELEC | Lo añade al grupo que se maneja a la vez |
| Vaciar | Lo quita de la casilla. El fichero no se borra |

Al **fundir**, si los dos clips se parecen poco, LoopGrid pasa por un tercero de la columna que haga de puente.

### Clips casi iguales {#parecidos}

El signo **≈** sale cuando un clip se parece mucho a otro de más arriba. El globo dice a cuál y cuánto. En su menú, «Cambiar por uno distinto» busca otro del mismo instrumento, en la canción o en tu librería.

### Partes de la canción {#partes}

Encima de la parrilla salen las partes de la canción (intro, estrofa, estribillo…) si la sesión las tiene medidas. Al pulsar una, entra un clip de esa parte en cada pista. Si la pulsas otra vez, entra otra combinación de la misma parte.

### Secuencias {#secuencias}

Una secuencia lanza sola varios clips de una columna, uno detrás de otro, y vuelve a empezar. Por ejemplo, 1-1-3-4: dos veces el primero, luego el tercero y el cuarto.

- El «+» de encima de la columna (⌃1 a ⌃8) abre el panel. Teclea los números de las escenas y pulsa ⏎.
- Elige cuántos compases suena cada una.
- «Guardar» la deja encima de la columna, para tocarla con un clic.
- LoopGrid también propone algunas: las que pasan mejor de un clip a otro.

### SELEC: varios clips a la vez {#selec}

Marca clips con ⌘-clic, o con ⇥ y sus teclas. Puede haber uno por pista. Con los marcados puedes:

- lanzarlos y pararlos en el mismo compás;
- hacer una variación mientras mantienes «Variar»: repetir un trocito, ir al revés, frenar, reordenar;
- ponerles el mismo efecto con el mismo mando.

### ARMAR y TROCEAR {#trocear}

**ARMAR** (Ñ) hace que el siguiente clip que toques no suene: queda preparado, con unas tijeras. **TROCEAR** lo corta por sus golpes y pone un trozo en cada pad. Se abre PADS y puedes tocar el clip con otro orden.

## Real y clones {#clones}

Algunas canciones tienen dos clases de sonido para la batería y el bajo:

- **Real**: el sonido sacado de la canción.
- **Clon**: una copia. El ordenador mide el clip real y lo **toca de nuevo desde cero**, con sonidos calculados. No usa ni un trozo del audio original.

### Los tres clones {#clones-tipos}

| En el clip pone | Nombre entero | Qué es |
|---|---|---|
| REAL | Real | El de la canción, sin clonar |
| CLON CASI | Clon casi igual | Los mismos golpes o notas, en el mismo sitio |
| CLON PAREC. | Clon parecido | Lo importante se queda; lo pequeño cambia |
| CLON LIBRE | Clon libre | Otro ritmo u otras notas, con el mismo aire |

### Saber cuál suena {#clones-cual}

- **En el clip**: la etiqueta de color, arriba a la derecha. Si no hay etiqueta, ese clip no tiene clones y suena el real.
- **En el globo del clip**: «Real o clon», con el nombre del original.
- **En el menú del clip** (↓ y su tecla): la lista con los cuatro, un punto en el que suena, el nombre de cada fichero y cuánto se parece al original.

El fichero de un clon lleva su tipo en el nombre: «Batería 1 casi igual», «Batería 1 parecida», «Batería 1 libre». El real empieza por el nombre de la canción.

### Cambiar de uno a otro {#clones-cambiar}

- **Un clip**: clic en su etiqueta pasa al siguiente. En su menú eliges uno concreto; I pasa al siguiente.
- **Todos**: el selector «Real o clon», encima de la parrilla. ⇧0 pasa al siguiente.

Si el clip está sonando, el cambio entra en el mismo punto, sin perder el compás. La elección se guarda con la sesión.

### Qué se puede ajustar al clonar {#clones-ajustes}

Desde la ventana se elige **cuál suena**. Cómo se fabrican los clones se decide antes, con un programa aparte (`imitate_loops.py`). Sus opciones son estas:

| Opción | Qué decide | De serie |
|---|---|---|
| `--baterias` | Qué loops de batería se clonan | 1, 2, 3 y 5 |
| `--bajos` | Qué loops de bajo se clonan | 1, 2, 3 y 5 |
| `--semilla` | Un número. Con otro salen otras variaciones | 1 |
| `--versiones` | La sesión en la que se meten los clones | Ninguna |
| `--de` | Usar clones ya hechos, sin tocarlos otra vez | No |

Esto otro está fijo dentro del programa:

- **Casi igual**: no cambia nada. Solo el sonido es nuevo.
- **Parecido, batería**: los golpes fuertes se quedan. De los flojos, uno de cada tres se mueve un poco o se calla.
- **Parecido, bajo**: las notas en los tiempos y las largas se quedan. De las demás, más de la mitad cambia a una nota cercana de la escala.
- **Libre, batería**: cada tiempo sale de otro compás de la canción.
- **Libre, bajo**: ritmo y notas al azar, con las costumbres y la escala de la canción.

Solo hay clones de batería y de bajo. La voz, las guitarras y los teclados no se clonan.

### Lo que dicen los porcentajes {#clones-parecido}

En el menú del clip, cada clon lleva dos números, medidos al hacerlo:

- **Ritmo** (o **notas**, en el bajo): cuántos golpes o notas coinciden con el real. En el «casi igual» está cerca del 90 %; en el «libre» es bajo a propósito.
- **Sonido**: cuánto se parece el timbre.

## Tempo, tono y compás {#tempo}

El número junto a «BPM» es el tempo de todo. Escribe otro y pulsa ⏎, o usa + y −. Los clips se estiran o se encogen sin cambiar de tono. Con dos canciones, las dos van al mismo tempo.

Cuanto más se aleja el tempo del original, más se nota el estirado. Un 10 % suele pasar inadvertido.

### Tono y escala {#tono}

El tono es la nota en la que descansa la música. Los clips se transponen lo menos posible para entrar en él. La percusión no se toca.

- Pulsa el tono para elegir la nota, y «mayor» o «menor» al lado. Mayor suele sonar más alegre; menor, más oscuro.
- La **escala** (natural, dórica, frigia, flamenca…) dice por qué notas se mueve un clip cuando lo subes o lo bajas por grados en su menú.
- Un clip puede no transponerse: apaga «Ajustar tono automáticamente» en su menú.

### Cuantizar {#cuantizar}

Dice a qué momento espera lo que lanzas para entrar.

| Valor | Cuándo entra |
|---|---|
| nada | Al instante |
| 1/4 | En el siguiente golpe del compás |
| 1/2 | En la siguiente mitad del compás |
| 1 compás | Al empezar el siguiente compás. Es lo normal |
| 2 compases | En el siguiente grupo de dos |

## El mezclador {#mezclador}

Debajo de cada pista:

- **■** la para al acabar el compás.
- **La barra que se mueve** es lo fuerte que suena ahora.
- **El deslizador** es el volumen. Doble clic: 0 dB, lo normal.
- **M** (mute) la calla. Sigue corriendo por debajo y, al quitarlo, vuelve a tiempo.
- **S** (solo) deja sonar solo esa, o las que lo tengan puesto.
- **FX** abre sus efectos.
- **Los auriculares** mandan la columna solo a tus auriculares. Está en [Auriculares](#auriculares).

A la derecha, el **Master** es el volumen de todo junto. Si su medidor se pone ámbar, bájalo.

### Efectos {#efectos}

Cada pista tiene tres huecos. En cada uno eliges un efecto y mueves un solo mando: a cero no hace nada.

| Efecto | A qué suena |
|---|---|
| Filtro | Más apagado, como desde otra habitación |
| Filtro HP | Sin graves. Bueno para preparar una subida |
| Delay | Ecos al compás |
| Reverb | Como dentro de una sala |
| Distorsión | Más sucio y con más fuerza |
| Chorus, phaser, flanger | Más ancho o con un barrido |
| Trémolo, autopan, gate | El volumen o el lado se mueven al compás |
| Bitcrusher, ring mod | Digital roto o metálico |
| Compresor | Más igualado y lleno |
| Ancho | Más abierto hacia los lados |

El botón redondo apaga un efecto sin perder dónde estaba el mando.

### Auriculares {#auriculares}

Para oír algo tú solo mientras los demás oyen el resto. Se abre con **⌃Ñ** o con el botón de los auriculares, arriba.

Hay dos salidas: **Altavoces**, lo que oye todo el mundo, y **Auriculares**, lo que solo oyes tú. De serie las dos son la del Mac y todo suena junto. Para separarlas:

1. Conecta los auriculares.
2. En **Altavoces**, elige los del MacBook. Hazlo aunque ya sonaran por ahí: al conectar unos auriculares Bluetooth, el Mac suele cambiar su salida a ellos.
3. En **Auriculares**, elige los tuyos.

LoopGrid lo recuerda para la próxima vez. Luego puedes mandar a los auriculares:

- **Una columna**: el botón de auriculares junto a M, S y FX, o su número en el panel. Deja de salir por los altavoces.
- **Un clip**: pasa el ratón por él y pulsa sus auriculares (o ↓, el clip y **H**). Suena solo para ti, a compás y sin efectos, y lo que suena en su columna sigue igual. Va uno a la vez. También vale con todo parado.

Con varias canciones cargadas, en los auriculares se oye también la que el crossfader tiene callada.

**Que lleguen a la vez.** El Bluetooth llega tarde. LoopGrid retrasa los altavoces lo que dice el Mac que tardan los auriculares. Si aun así no cuadra, ponte un auricular, deja la otra oreja libre y mueve el **ajuste a oído** hasta que coincidan. A cambio, lo que tocas tarda más en oírse: para los PADS, o con JUNTOS, mejor apagarlo.

Si los auriculares se desconectan, lo que les mandabas se calla. No salta a los altavoces.

## AUTO: que toque solo {#auto}

Con AUTO (0), LoopGrid toca la sesión. Va por frases de 8 compases y sigue una curva: intro, subida, pico, descanso, y otra vez. Según la intensidad de cada frase decide cuántas pistas suenan y con qué clips.

- **− y +**: menos o más intensidad en las próximas frases.
- **Quieto**: la próxima frase repite lo que suena.
- **Cambia ya**: no espera al final de la frase.
- **Drop**: entra todo a la vez. **Break**: se queda la base.
- **Más despacio** (⌃.): frases de 16 o 32 compases.
- **Probar** (⌃9): busca pasos nuevos entre los clips con más estrellas.

Si lanzas o paras algo tú, esa pista es tuya hasta el final de la frase. AUTO sigue con las demás.

### Estrellas {#estrellas}

Pon de 1 a 5 estrellas a lo que suena. AUTO lo recuerda, por clip y por pareja de clips, y elige más lo que te gusta.

### ¿Y ahora? {#y-ahora}

La bombilla (P) propone dos o tres ideas para seguir: que entre una pista callada, cambiar un clip por otro, quitar algo para que la música respire. Cada tarjeta dice por qué. Un clic la hace, a compás.

### Órdenes por voz {#voz}

⇧P y habla. Se reconoce en este Mac: no se envía ni se guarda nada.

| Para | Di |
|---|---|
| Tempo | «más rápido», «un poco más lento», «a 110» |
| Pistas | «sube la batería», «quita la voz», «vuelve la voz», «solo la guitarra» |
| Clips | «pon el bajo 3», «escena 2», «estribillo» |
| Tono | «sube el tono», «en la menor» |
| AUTO | «enciende auto», «más intensidad», «drop», «cinco estrellas» |
| Todo | «play», «para todo» |

## PADS {#pads}

Dieciséis pads para tocar la batería con el ratón o con el teclado (de Z a V la fila de abajo, de 1 a 4 la de arriba). Suenan encima de lo que esté tocando la parrilla.

- **Banco** (5): el juego de sonidos. También puede ser un clip troceado.
- **BATERÍA / NOTAS** (6): un sonido por pad, o un mismo sonido en las notas de la escala. En la escala no hay notas malas.
- **LOOP** (⇧G): al mantener un pad, su sonido se repite entero, de principio a fin, hasta que sueltes. Se enciende solo al trocear un clip y se apaga al volver a un banco de batería. Un toque corto lo toca una vez.
- **REPEAT** (G): al mantener un pad, el golpe se repite solo a compás, a la velocidad de al lado. Corta el sonido si es más largo. LOOP y REPEAT no van a la vez.

### Grabar un patrón {#pads-grabar}

1. Pulsa **REC** (T). Graba en bucle, encima de lo que ya haya.
2. Toca. Cada vuelta se puede deshacer con J.
3. **Cuantizar** (U) lleva los golpes a su sitio. **Swing** les da balanceo.
4. Abajo ves el patrón por casillas. Un clic pone o quita un golpe.

El largo es de 1, 2 o 4 compases y ×2 lo duplica. Se guarda con la sesión.

### Lecciones {#lecciones}

B abre la lista: pulso, bombo y caja, rock, house, boom bap, dembow, trap… Los pads que tocan se encienden en ámbar justo antes. Cada golpe se puntúa: a tiempo, pronto o tarde. «Escuchar» la toca sola y «Lluvia» enseña las notas cayendo.

## SCRATCH {#scratch}

Un clip que ya suena, movido como un disco. Elige la pista (1 a 8) y arrastra la onda: hacia un lado va adelante y hacia el otro, atrás. A la velocidad del ratón, la del sonido.

- **CORTE** (F, mantener): lo calla mientras lo pulsas.
- **H, J y K** (mantener): el disco parado, atrás y adelante.
- **Q, W, E, R**: cuánto clip se ve. Con menos, el movimiento es más fino.
- Al soltar, el clip vuelve a su sitio del compás.

## PAISAJES {#paisajes}

Un paisaje es una combinación de clips: cuál suena en cada pista. Haz clic en uno y suena.

Cada miniatura es la parrilla en pequeño: las columnas son las pistas y las filas, las escenas. En verde, los clips que suenan; los demás salen apagados, en su sitio. En la grande de «Siguientes» se leen los nombres.

**Cada canción trae unos cuantos ya hechos** la primera vez que la abres:

- Uno por cada parte de la canción (Intro, Estrofa, Estribillo…) y casi siempre otro **suave**: los mismos clips sin la batería.
- Alguno más por carácter: Calma, Groove, Melódico, Con voz.
- Los pasos entre ellos, con su nota: las partes en el orden de la canción, y los demás unidos a la parte que mejor les va.

Llevan su nombre debajo del dibujo. Si a una canción no se le han medido las partes, salen solo por carácter. Si ya tenías menos de cuatro, los preparados se añaden detrás; con cuatro o más, no se toca nada. En una sesión nueva, que llenas tú, no se prepara nada.

LoopGrid añade los tuyos solo: cuando una combinación se mantiene 4 compases, al seguir una sugerencia y al poner estrellas. Los que borres no vuelven.

- **Siguientes**: el de ahora en el centro y los mejores para seguir, con su nota.
- **Lineal**: todos, en el orden en que se guardaron.
- **Red**: todos en un mapa, unidos por los pasos que mejor suenan.

### La nota de 0 a 100 {#nota}

Dice lo bien que se pasa de un paisaje a otro. Cuenta la tonalidad, la energía (ni plano ni brusco) y cuántas pistas cambian: una o dos es suave, muchas es un corte.

### La Red {#red}

Cada marco es un paisaje. Su color va del azul (el primero) al rojo (el último). Las líneas son los pasos: más gruesa, mejor nota; llena, si ya la has hecho; a rayas, si solo es posible.

Arrastra para moverte, I y O acercan y alejan, y esc vuelve a enseñarlos todos.

### Morphing {#morphing}

Con «Morphing» encendido (M), ir a un paisaje no corta: lo que suena se funde con lo nuevo. Abajo sale un mando de A (de donde sales) a B (a donde vas). Avanza solo, al compás. Si lo mueves tú, manda tu mano; al soltarlo sigue hasta B.

### Travesía {#travesia}

Una travesía va de un paisaje a otro que está lejos, pasando por otros intermedios que encajan. ⇧T abre su panel:

- **Desde** y **hasta**.
- **Compases**: cuánto suena cada paso.
- **Intensidad**: a la izquierda va directo; a la derecha sube de energía antes de llegar.
- **Cómo se pasa**: de golpe, con volumen, con filtro, pista a pista o fundiendo.

El paso con el signo ‡ es el más difícil del camino.

### Generar {#generar}

A abre «Generar»: combina tus clips en paisajes nuevos, del tipo que pidas (calma, groove, melódico, con voz, lleno). Solo salen los que llegan a la nota mínima. «Buscar caminos» encuentra recorridos de varios paisajes que suben, bajan o hacen un arco.

## Varias canciones a la vez {#platos}

LoopGrid tiene cuatro platos. **A** manda: los demás van a su tempo y en su compás.

- **A y B** (⇧← y ⇧→): dos canciones que se mezclan.
- **C y D** (⇧' y ⇧¡): de fondo, para dar ritmo, o en la red con las demás.
- El plato encendido en naranja es el que ves y manejas en todas las páginas. Los otros siguen sonando.
- **Platos y mashups** (⇧↓) carga una canción en un plato y guarda o abre una mezcla.

### Crossfader, curva y tono {#crossfader}

El crossfader reparte el sonido: a la izquierda A, a la derecha B, en el centro las dos. ⌥← y ⌥→ lo mueven y ⌥↓ lo centra.

- **Curva suave**: el volumen total no cambia al pasar. **Curva corte**: las dos enteras hasta casi el borde, como en el scratch.
- **Tono** (⇧↑): que B vaya al tono de A, A al de B, o un punto intermedio.

### El crossfader solo {#crossfader-solo}

⇧⏎ y se mueve él, al compás. Cinco maneras:

| Manera | Qué hace |
|---|---|
| Vaivén | Va despacio de una a otra y vuelve |
| Por turnos | Una entera y, en el último compás, la otra |
| Al azar | A un punto cualquiera, rápido o lento |
| Cortes | Salta de golpe, al ritmo |
| Que escuche | Mira qué suena en cada una y decide |

«Cada» dice cada cuántos compases cambia. Al lado explica lo que está haciendo y por qué. Si lo mueves tú, te hace caso hasta el siguiente cambio.

### Platos C y D: de fondo y en la red {#red-canciones}

Una canción **de fondo** tiene su propio volumen y empieza solo con su batería.

- **▶ ritmo** lanza su siguiente loop de batería.
- **Entra sola**: sube cuando lo que se oye no lleva batería y se va cuando la lleva.

Si la pones **en la red**, el crossfader se convierte en un triángulo (o un cuadrado). Arrastra el punto: en una letra suena solo esa canción, en una línea las dos que une y dentro, varias.

## Compartir y sacar la música {#compartir}

⌥P comparte lo que acaba de sonar, aunque no estuvieras grabando: los últimos 15, 30 o 60 segundos.

- **Vídeo**, cuadrado o vertical, con el título si quieres.
- **Audio** solo.
- **Enlace web**: lo sube a tu servidor y copia la dirección. Dura 30 días y se puede retirar antes. Quien tenga el enlace puede oírlo.

### A Ableton Live {#ableton}

⌘E crea un proyecto de Ableton Live con toda la parrilla: las 8 pistas, los clips en su casilla, los volúmenes y el tempo. Lleva los audios originales y se puede cambiar todo en Live. ⌥⏎ hace lo mismo solo con lo que suena ahora.

## Otros aparatos {#aparatos}

El sonido puede salir del Mac mientras lo tocas desde otro sitio.

### iPad y iPhone {#ipad}

La app del iPad y la del iPhone encuentran el Mac solas, por la wifi o por cable. Pueden trabajar de dos maneras:

- **Mando**: suena el Mac y el iPad lo maneja.
- **Autónomo**: suena el iPad, aunque el Mac esté apagado.

### Mac + iPad {#mac-ipad}

⇧Ñ abre el panel. Tiene dos cosas:

- **A quién maneja el Launch Control**: automático, este Mac o el iPad; y qué plato.
- **JUNTOS**: el mismo tema en los dos, en el mismo compás. Suena uno, el que elijas, y se toca desde los dos. Los audios tienen que estar en ambos.

Conviene que el Mac y el iPad lleven la misma versión.

### Launch Control XL 3 {#launch-control}

Los faders son los volúmenes. La fila de botones de arriba es solo y la de abajo, mute. Los mandos giratorios mueven los efectos y se iluminan con el color de su pista. Con Shift, las filas de botones manejan AUTO y las estrellas.

### Una tableta vieja como mando {#tableta}

⇧< enciende una página web en el Mac. Abre en la tableta la dirección que sale y escribe el código. Sirve cualquier tableta o móvil con navegador, también un iPad 2. No se instala nada y el sonido sale por el Mac.

Va por la wifi sin cifrar: úsalo solo en una red de confianza y apágalo al acabar.

### CONEXIONES {#conexiones}

⌘6 enseña un mapa: a la izquierda lo que manda, en medio este Mac y a la derecha por dónde sale el sonido. De cada aparato dice la versión, si va por cable, wifi o Bluetooth, el protocolo y lo que tarda.

La **latencia** es el retraso, en milisegundos. Por debajo de 10 no se nota; por encima de 30, al tocar los pads, sí. Los números con ≈ están calculados, no medidos.

### Claude {#claude}

Con la app abierta, Claude puede manejar LoopGrid desde Claude Code: ver qué suena, lanzar clips, cambiar el tempo o encender AUTO. Se lo pides hablando normal.

## Preparar canciones {#canciones}

Una canción se convierte en parrilla en tres pasos, con un programa aparte (`song_grid.py`):

1. **Separar** los instrumentos: batería, bajo, voz, guitarra, teclas y el resto.
2. **Cortar** cada uno en loops de 1, 2 o 4 compases que cierran sobre sí mismos.
3. **Elegir** ocho por columna que sean distintos de verdad.

Si la canción no da ocho distintos, se hacen variaciones y el nombre lo dice: lento, solo platos, sin graves, al revés, suelto, con cortes…

### NOVEDADES {#novedades}

⌘5: qué trae cada versión, con una casilla para tachar lo que ya has probado. F deja solo lo que falta. Arriba a la derecha están siempre el número de versión y cuándo se hizo.

## Si algo falla {#problemas}

| Qué pasa | Qué mirar |
|---|---|
| No suena nada | ¿Hay algún clip verde? ¿Está el Master bajado, o el solo puesto en otra pista? |
| Un clip está en rojo | Su fichero ya no está donde estaba. Cárgalo otra vez |
| Suena a cortes | Mira la CPU, arriba a la derecha. Por encima del 70 % hay riesgo: quita efectos o platos |
| Un clip va al doble o a la mitad | Pon los BPM en el nombre del fichero y cárgalo de nuevo |
| El iPad no encuentra el Mac | ¿Están en la misma wifi? Prueba con el cable |
| No salen los globos | Mira si pone «Ayuda: no», arriba a la derecha (⇧º) |
