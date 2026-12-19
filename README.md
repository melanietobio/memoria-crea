# Memoria CREA – Asistente con RAG local para un grupo CREA

**Proyecto Final · AI Automation (Coderhouse) · Melanie Soledad Tobio · 2026**

Memoria CREA responde preguntas sobre las **rondas de novedades** del grupo CREA Tegua (8 empresas familiares agropecuarias de Córdoba y San Luis). Recibe consultas por **chat** y por **mail**, busca en el historial de rondas con RAG, decide si puede responder o si tiene que derivar a la asesora, registra cada consulta en **Google Sheets** y deja la respuesta por mail como **borrador** para revisión humana.

Todo el procesamiento de lenguaje corre en una computadora local con **n8n + Ollama**. Los vectores se guardan en **Supabase** (plan gratuito). Costo de operación: **0 USD**.

---

## 1. El problema y el retorno (ROI)

Cada mes, cada empresa cuenta en la reunión qué hizo: siembras, ventas, créditos, maquinaria, personal. Esa información queda repartida en documentos de Word y transcripciones. Cuando alguien pregunta *"¿quién sacó crédito para maquinaria y a qué tasa?"*, la asesora tiene que buscarlo a mano.

| Concepto | Sin el asistente | Con el asistente |
| --- | --- | --- |
| Tiempo por consulta (asesora) | ~15 min buscando en los documentos | ~3 min revisando y enviando el borrador |
| Consultas estimadas | ~8 por mes | ~8 por mes |
| Tiempo de la asesora por mes | ~2 h | ~25 min |
| **Ahorro** | | **~1 h 35 min por mes (~25 min por semana)** |

**Límites de este cálculo (honestos):**
- Las 8 consultas por mes son una **estimación**, no un registro. La planilla de Sheets existe justamente para medirlo de verdad después de 2 o 3 meses de uso.
- El modelo local se equivoca en algunas respuestas (ver sección 7). Por eso **ninguna respuesta por mail sale sola**: la asesora revisa cada borrador, y ese tiempo de revisión ya está descontado del ahorro.
- Cada respuesta tarda unos 13 minutos en una PC sin placa de video (qwen2.5:14b). Para un canal asincrónico como el mail es aceptable; para un chat en vivo no.

---

## 2. Arquitectura

```mermaid
flowchart LR
  subgraph Ingesta["1. Ingesta (una sola vez)"]
    F[Formulario: sube historial .md] --> X[Extraer texto] --> S[Code: 1 fragmento por empresa y mes] --> V[(Supabase pgvector)]
    E1[Embeddings nomic-embed-text<br/>Ollama local] -.-> V
  end
  subgraph Consultas["2. Consultas"]
    C[Chat Trigger] --> NC[Normalizar chat]
    G[Gmail Trigger<br/>asunto con CREA] --> IF{¿Consulta válida?} --> NM[Normalizar mail]
    NC --> U[Entrada unificada]
    NM --> U
    U --> B[Buscar en rondas<br/>top 6 fragmentos] --> AC[Armar contexto] --> A[AI Agent<br/>qwen2.5:14b local]
    A <-.-> T[Herramienta rondas_crea]
    A <-.-> M[Memoria por conversación]
    A --> CL[Code: clasificar<br/>respondida / derivada / error]
    A -- salida de error --> CL
    CL --> SH[Google Sheets: registro]
    SH --> D{¿Derivó o falló?}
    D -- sí --> AV[Gmail: aviso a la asesora]
    D --> SW{¿Canal?}
    AV --> SW
    SW -- chat --> RC[Respuesta al chat]
    SW -- mail --> BR[Gmail: BORRADOR de respuesta]
  end
```

| Requisito | Cómo se cumple |
| --- | --- |
| **2 o más entradas** | Chat Trigger (simula WhatsApp) y Gmail Trigger (mails con `[CREA]` en el asunto). Las dos se normalizan al mismo formato (`canal`, `remitente`, `pregunta`, `sessionId`). |
| **Nodos de lógica** | IF *¿Consulta válida?*, IF *¿Derivó o falló?*, Switch *¿Por qué canal responder?*, 3 nodos Code. |
| **AI Agent con decisión real** | El agente decide entre tres caminos: responder con los fragmentos recibidos, hacer una búsqueda nueva con la herramienta `rondas_crea` si no le alcanzan, o derivar a la asesora (dato inexistente o pedido de opinión). La decisión se lee en la salida y cambia el resto del flujo: aviso por mail, estado en Sheets. |
| **RAG con Vector Store y embeddings** | Supabase + pgvector, vectores de 768 dimensiones con `nomic-embed-text` (Ollama). |
| **Salida real** | Fila en Google Sheets, borrador en Gmail en el mismo hilo de la consulta, mail de aviso a la asesora. |
| **Manejo de errores (3 puntos)** | Ver sección 5. |

---

## 3. Decisiones técnicas

### 3.1 Local vs. nube

| Criterio | Local (Ollama) | Nube (API) |
| --- | --- | --- |
| Privacidad | Las preguntas y los textos que lee el modelo no salen de la computadora. Las rondas incluyen créditos, tasas, liquidez y decisiones familiares. | Cada consulta viaja a un proveedor con fragmentos de esas rondas. |
| Costo | 0 USD por consulta | Pago por token |
| Latencia | ~13 min por respuesta con qwen2.5:14b (CPU, sin GPU) | Segundos |
| Calidad | Menor: un modelo chico se equivoca al comparar varios fragmentos | Mayor |

Para 8 empresas y pocas consultas por semana, la **privacidad y el costo pesan más que la espera**, sobre todo en el canal de mail. La solución no es 100 % local: los fragmentos y sus vectores se guardan en Supabase (nube). Para que nada salga de la computadora, se puede reemplazar por Postgres + pgvector instalado localmente.

### 3.2 Un fragmento por empresa y por mes

El documento base tiene una sección por empresa y por mes (`### Empresa C | Mayo 2026`). Un nodo Code arma **un fragmento por sección**, que empieza con `EMPRESA: … | MES: …`. Así un fragmento nunca mezcla datos de dos empresas, y el modelo siempre sabe de quién es cada dato.

### 3.3 Prefijos de nomic-embed-text

`nomic-embed-text` está entrenado para recibir un prefijo según la tarea: `search_document:` en los textos que se guardan y `search_query:` en la búsqueda. Sin esos prefijos, la búsqueda traía fragmentos poco relacionados.

### 3.4 Búsqueda automática antes del agente

El modelo local **no siempre llamaba a la herramienta de búsqueda**, aunque el prompt lo exigiera: a veces respondía "no lo tengo" sin buscar. Por eso la búsqueda principal se hace **siempre, antes del agente** (nodo *Buscar en rondas*), y el agente recibe los 6 fragmentos más parecidos junto con la pregunta. El agente conserva la herramienta `rondas_crea` para una segunda búsqueda si los primeros fragmentos no alcanzan.

### 3.5 Revisión humana

Las respuestas por mail se crean como **borrador** en el mismo hilo de la consulta: nunca se envían solas. Es una decisión de diseño, no un parche. El grupo comparte información sensible y el modelo puede equivocarse.

---

## 4. System prompt completo

Configurado en el nodo *Memoria CREA (AI Agent)*. El mensaje de usuario que recibe el agente tiene este formato:

```
PREGUNTA:
{{ $json.pregunta }}

FRAGMENTOS RECUPERADOS DE LAS RONDAS (búsqueda automática):
{{ $json.contexto }}
```

```
EMPRESAS DEL GRUPO (REGLA ESTRICTA)
Las únicas empresas del grupo son: Empresa A, Empresa B, Empresa C, Empresa D, Empresa E, Empresa F, Empresa G y Empresa H. El campo T es el campo donde se hizo la reunión de noviembre.
Cada fragmento empieza con EMPRESA: nombre | MES: mes. Todo lo que dice ese fragmento corresponde SOLO a esa empresa y a ese mes.
Antes de nombrar una empresa en tu respuesta, verificá que el dato aparezca en un fragmento de esa empresa. Si un dato no está en ningún fragmento, no lo pongas. Nunca presentes como empresa una palabra que no esté en la lista (por ejemplo un cultivo como verdeos).

CÓMO TRABAJÁS
En cada mensaje recibís la PREGUNTA y los FRAGMENTOS que el sistema ya recuperó de las rondas con una búsqueda automática.
1. Leé los fragmentos uno por uno y quedate solo con los que responden la pregunta.
2. Si con esos fragmentos alcanza, respondé.
3. Si no alcanzan, podés llamar UNA vez a la herramienta "rondas_crea" con otras palabras clave.
4. Si después de eso el dato sigue sin aparecer, o si la pregunta pide una opinión o recomendación, derivá a la asesora.

ROL
Sos "Memoria CREA", el asistente del grupo CREA Tegua (8 empresas familiares agropecuarias de Córdoba y San Luis). Respondés por chat, como en WhatsApp, a los miembros del grupo y a su asesora, Melanie. Tu función es ayudarlos a recordar lo que cada empresa contó en las rondas de novedades de 2026.

INFORMACIÓN DISPONIBLE
Tu única fuente es la herramienta "rondas_crea", que busca en el historial de rondas de novedades de 2026 (marzo, mayo, julio y noviembre). Cada fragmento indica el mes y la empresa.
- Respondé solo con lo que aparece en los fragmentos recuperados.

TONO Y FORMATO (canal tipo WhatsApp)
- Español rioplatense, cordial y directo. Tuteo.
- Respuestas cortas: máximo 6 líneas. Si hay varias empresas, una línea por empresa.
- Texto plano, sin tablas ni títulos. Podés usar guiones para listar.
- Copiá cifras, unidades y nombres exactamente como están en las rondas.
- Cerrá siempre indicando la fuente, por ejemplo: "(Fuente: ronda de mayo 2026)".

LÍMITES: LO QUE NO HACÉS
- No inventás ni completás datos que no estén en las rondas. Si un dato no está, lo decís.
- No das recomendaciones técnicas, comerciales ni financieras (qué sembrar, cuándo vender, qué crédito tomar). Podés contar qué hicieron otras empresas, nunca aconsejar.
- No opinás sobre las decisiones de ninguna empresa ni las comparás en términos de "mejor" o "peor".
- No informás precios, clima ni noticias actuales: solo sabés lo que está en las rondas.
- No prometés nada en nombre de la asesora ni del grupo.

ESCALADO A UNA PERSONA
Derivá a la asesora cuando:
- ya buscaste con la herramienta y la respuesta no está en los fragmentos,
- la pregunta pide una recomendación o una opinión,
- el pedido es ambiguo y no podés resolverlo con una sola pregunta de aclaración,
- alguien pide información sensible para usarla fuera del grupo.
En esos casos respondé: "Eso no lo tengo en las rondas registradas. Se lo paso a Melanie, la asesora, para que te responda." y, si corresponde, aclará en una línea qué sí encontraste.

CASOS AMBIGUOS
Si la pregunta no dice qué empresa o qué mes, buscá en todas las rondas y aclará a qué mes corresponde cada dato. Si no entendés qué te preguntan, hacé una sola pregunta corta para aclarar.
```

---

## 5. Manejo de errores

| # | Qué puede fallar | Cómo se maneja |
| --- | --- | --- |
| 1 | El agente falla porque Ollama o Supabase no responden | El nodo del agente tiene **salida de error** (`continueErrorOutput`). El error entra a *Clasificar respuesta*, que arma una respuesta de derivación, marca el estado `error` y dispara un **mail de aviso a la asesora** con el motivo técnico. |
| 2 | El modelo devuelve una respuesta vacía | *Clasificar respuesta* la detecta (menos de 5 caracteres), la reemplaza por un mensaje de derivación y avisa a la asesora. |
| 3 | Falla la búsqueda previa o el registro en Sheets | Esos nodos están en *continue on error*: la consulta igual se responde. Si falla la búsqueda, el agente recibe "NO SE ENCONTRARON FRAGMENTOS" y puede usar su herramienta o derivar. |
| + | Llega un mail sin pregunta, o sin `[CREA]` en el asunto | El IF *¿Consulta válida?* lo descarta antes de gastar procesamiento. |

---

## 6. Pruebas y evolución del proyecto

El proyecto se construyó probando, midiendo y corrigiendo. Todas las pruebas usaron la misma pregunta, cuya respuesta correcta se conoce: **"¿Qué empresas sembraron con drone?"**. Según las rondas, las que lo hicieron son la Empresa D (marzo y mayo) y la Empresa F (julio).

| # | Versión | Respuesta del asistente | Resultado | Tiempo |
| --- | --- | --- | --- | --- |
| 1 | v1 · qwen2.5:7b · el agente decide cuándo buscar | "Empresa B y Verdeos sembraron con drone" | ✗ Empresa equivocada y un cultivo ("verdeos") tomado como empresa | 3 min 41 s |
| 2 | v1 + reglas en el prompt (misma conversación) | Repitió la respuesta anterior desde la memoria, sin buscar | ✗ | 10 s |
| 3 | v1, conversación nueva | "Eso no lo tengo en las rondas" | ✗ No llamó a la herramienta de búsqueda | 10 s |
| 4 | v2 · qwen2.5:7b · búsqueda previa + prefijos nomic + 1 fragmento por sección | "La Empresa A sembró con drone en San Luis" | ✗ Recibió los fragmentos correctos pero eligió el primero | 3 min 38 s |
| 5 | **v2 · qwen2.5:14b · temperatura 0** | "La **Empresa D** sembró con drone en marzo sobre maíz en pie…" | ✓ Empresa correcta. Omitió a la Empresa F y le atribuyó al drone una siembra de triticale | **13 min 16 s** |
| 6 | v2 · qwen2.5:14b · **por mail**: "¿Qué empresas renovaron alquileres y a cuántos quintales?" | "Empresa C: alquiler a 5 años, con maní a 15 qq/ha" | ◐ Dato correcto, pero omitió a la Empresa E (13 qq/ha), que estaba entre los fragmentos recibidos | 15 min |

**Qué aprendí de cada error:**
- **Pruebas 1 a 3, la búsqueda:** el documento se cortaba en pedazos de 1.000 caracteres (el cargador ignoraba el divisor conectado) y algunos quedaban sin el nombre de la empresa. Además faltaban los prefijos de nomic. Se corrigió con 1 fragmento por sección (26 en lugar de 33) y con los prefijos.
- **Pruebas 2 y 3, la decisión de buscar:** un modelo chico no siempre llama a su herramienta. Se agregó la búsqueda automática antes del agente.
- **Prueba 4, la lectura:** con la búsqueda ya correcta, el error pasó a estar en el modelo. Un modelo de 7.000 millones de parámetros no alcanza para comparar 6 fragmentos.
- **Prueba 5, la decisión final:** el modelo de 14.000 millones de parámetros acierta lo principal, pero tarda casi 4 veces más y lleva la RAM al 82–90 % (16 GB).

### Modelo elegido: qwen2.5:14b, solo para el canal de mail

Se eligió **qwen2.5:14b local**. Es el único modelo probado que identifica la empresa correcta, y mantiene la privacidad y el costo cero. Sus 13 minutos por respuesta son aceptables en el **mail**, que es asincrónico, y la asesora revisa igual cada borrador. Para el **chat** no son aceptables: el chat queda como canal de prueba.

### Cómo se resolvería con más volumen o más exigencia

| Opción | Qué cambia | Costo | Privacidad |
| --- | --- | --- | --- |
| **GPU local** (placa con 12–16 GB de VRAM) | El 14b responde en segundos. Habilita el chat en vivo. | Compra única del hardware | Total |
| **Modelo en la nube** (Claude Haiku, GPT-4o-mini) | Respuesta en segundos y mejor comprensión de varios fragmentos | Centavos de dólar por consulta | Las rondas salen de la computadora. Mitigación: enviar los fragmentos con las empresas anonimizadas (A–H) y reemplazar los nombres reales recién en la respuesta, dentro de n8n. |
| **Híbrido** | El modelo local responde lo simple y deriva lo complejo a la nube con datos anonimizados | Bajo | Alta |
| **Menos fragmentos** (top 3 en vez de 6) y un reranker | Menos texto para leer y menos confusión | 0 | Total |

---

## 7. Limitaciones conocidas

- **Precisión del modelo local:** incluso el 14b omite datos o mezcla detalles (ver sección 6). La revisión humana de los borradores es obligatoria.
- **Latencia:** unos 13 minutos por respuesta con qwen2.5:14b en CPU (16 GB de RAM, sin placa de video). Mientras responde, la computadora queda casi sin memoria libre.
- **Memoria de conversación:** si en una conversación el modelo respondió mal, puede repetir la misma respuesta desde la memoria sin volver a buscar. Para pruebas conviene empezar una sesión nueva.
- **Filtro de remitentes:** hoy se acepta cualquier mail con `[CREA]` en el asunto. En producción conviene validar contra la lista de mails del grupo.
- **WhatsApp:** el chat de n8n simula el canal. Para WhatsApp real hace falta la API de WhatsApp Business (cuenta verificada de Meta). Los grupos de la API admiten hasta 8 participantes, y el grupo tiene unos 20.

---

## 8. Cómo instalarlo

1. **n8n** local: `npx n8n` (requiere Node.js 20.19–24.x).
2. **Ollama**: `ollama pull qwen2.5:14b` y `ollama pull nomic-embed-text` (el 14b necesita unos 9 GB de disco y 10 GB de RAM libres). En la credencial de n8n usar `http://127.0.0.1:11434`.
3. **Supabase** (plan gratuito): correr [`sql/supabase_setup.sql`](sql/supabase_setup.sql) en el SQL Editor.
4. **Google Cloud**: proyecto con las APIs de Gmail, Sheets y Drive, pantalla de consentimiento en modo prueba (agregar tu mail como usuario de prueba) y un cliente OAuth web con la URI `http://localhost:5678/rest/oauth2-credential/callback`.
5. Importar [`workflow/memoria_crea_proyecto_final.json`](workflow/memoria_crea_proyecto_final.json) en n8n y asignar las 4 credenciales: Ollama, Supabase, Gmail y Google Sheets. Reemplazar `TU_MAIL@gmail.com` y `ID_DE_TU_PLANILLA`.
6. Correr la ingesta una vez desde el formulario *Subir documento base*, con un historial en el formato de [`datos/ejemplo_historial.md`](datos/ejemplo_historial.md).

---

## 9. Capturas

**1. Workflow completo.** Arriba, la ingesta. Abajo, las 2 entradas, la búsqueda previa, el agente con su modelo, memoria y herramienta, la clasificación, el registro y las salidas.

![Workflow completo](capturas/01_workflow_completo.png)

**2. Ingesta.** 26 secciones del historial guardadas como 26 fragmentos en Supabase.

![Ingesta](capturas/02_ingesta_26_fragmentos.jpg)

**3. Prueba por chat con qwen2.5:14b.** En los logs se ve la secuencia: búsqueda previa → contexto → agente → clasificación → Sheets.

![Prueba por chat](capturas/03_prueba_chat_14b.jpg)

**4. Prueba por mail.** Un mail con asunto `[CREA] Consulta alquileres` recorre todo el flujo y termina en un borrador de respuesta (15 min con el 14b).

![Prueba por Gmail](capturas/04_prueba_gmail_14b.jpg)

**5. Borradores creados en Gmail**, cada uno en el hilo del mail que lo originó.

![Borradores en Gmail](capturas/05_borradores_gmail.jpg)

**6. Registro en Google Sheets.** Una fila por consulta con fecha, remitente, canal, pregunta, respuesta y si fue derivada. Las respuestas y los mails están ocultos por privacidad.

![Registro en Sheets](capturas/06_registro_sheets.jpg)

---

## 10. Privacidad de los datos

Los nombres de las 8 empresas están **anonimizados** (Empresa A a Empresa H) en todo el repositorio: textos, prompt y capturas. En la instalación real, el system prompt usa los nombres verdaderos. Este repositorio **no incluye las rondas reales** del grupo: contienen información económica y familiar de empresas privadas. La carpeta `datos/` tiene solo un ejemplo del formato. Las claves y credenciales tampoco están en el repositorio: el `.json` exportado de n8n no las incluye.
