/* Review board calls: tap an option, then queue that answer to the worker.
 *
 * Copy this file beside the board and load it last in <body> with
 * <script src="board-calls.js"></script>. It wires every open call written as:
 *
 *   <form id="call-direction" data-board-call="call-direction">
 *     <h3>Which way should the map go?</h3>
 *     <label><input type="radio" name="pick" value="a"> <span data-words>Paper map</span> <em data-pick>my pick</em></label>
 *     <label><input type="radio" name="pick" value="b"> <span data-words>Night city</span></label>
 *     <button type="submit">Queue answer</button>
 *     <span data-call-status role="status" aria-live="polite"></span>
 *   </form>
 *
 * The call's id is data-board-call; its question is the form's first heading
 * or legend; each option is a radio whose value is its short id and whose
 * words are the label's [data-words] text, else the whole label's text less
 * its [data-pick] marker, the worker's own pick named beside the option.
 * Picking only changes the page. "Queue answer" queues exactly one answer per
 * call through window.lavish.queuePrompt, tagged `choice`, whose text names the
 * call id and the option's words, which is what the worker reads back.
 * Queuing the same call again replaces its unsent answer (queueKey).
 * The form's data-state is "queued" once the current pick is queued and
 * "picked" after any change, so the page can style the difference; a pick
 * changed after queuing leaves the earlier answer queued until it is queued
 * again, and the status line says so.
 * The Context data schema is fm-board-call.v1, which the keyed-answer intake
 * for Bearings deliberately does not read.
 */
(function () {
  "use strict";

  function clean(s) {
    return String(s || "").replace(/\s+/g, " ").trim();
  }

  function question(form) {
    var head = form.querySelector("h1, h2, h3, h4, h5, h6, legend");
    return head ? clean(head.textContent) : "";
  }

  function words(input) {
    var label = input.closest("label");
    if (!label) return clean(input.value);
    var marked = label.querySelector("[data-words]");
    if (!marked) {
      marked = label.cloneNode(true);
      Array.prototype.forEach.call(marked.querySelectorAll("[data-pick]"), function (pick) {
        pick.remove();
      });
    }
    return clean(marked.textContent) || clean(input.value);
  }

  function statusOf(form) {
    var status = form.querySelector("[data-call-status]");
    if (!status) {
      status = document.createElement("span");
      status.setAttribute("data-call-status", "");
      status.setAttribute("role", "status");
      status.setAttribute("aria-live", "polite");
      form.appendChild(status);
    }
    return status;
  }

  function wire(form) {
    var id = clean(form.getAttribute("data-board-call"));
    if (!id) return;
    form.setAttribute("data-lavish-question", id);
    var status = statusOf(form);
    var queued = false;
    /* A reload can restore a pick the browser remembered; it is not queued. */
    if (form.querySelector('input[type="radio"]:checked')) {
      form.setAttribute("data-state", "picked");
      status.textContent = "Picked, not queued yet.";
    }

    form.addEventListener("change", function (event) {
      if (!event.target || event.target.type !== "radio") return;
      form.setAttribute("data-state", "picked");
      status.textContent = queued
        ? "Changed. Queue it again to replace the queued answer."
        : "Picked, not queued yet.";
    });

    form.addEventListener("submit", function (event) {
      event.preventDefault();
      var picked = form.querySelector('input[type="radio"]:checked');
      if (!picked) {
        status.textContent = "Pick an option first.";
        return;
      }
      var option = clean(picked.value);
      var said = words(picked);
      var title = question(form);
      var answer = option && option !== said ? option + " - " + said : said;
      if (!(window.lavish && typeof window.lavish.queuePrompt === "function")) {
        status.textContent = "This page is not open in Lavish, so nothing was queued.";
        return;
      }
      window.lavish.queuePrompt(
        "Answer to " + id + (title ? ' ("' + title + '")' : "") + ": " + answer + ".",
        {
          tag: "choice",
          text: id + ": " + answer,
          element: form,
          queueKey: id,
          data: { schema: "fm-board-call.v1", call: id, option: option, words: said }
        }
      );
      queued = true;
      form.setAttribute("data-state", "queued");
      status.textContent = "Queued. Press Send to Agent to send it.";
    });
  }

  var forms = document.querySelectorAll("form[data-board-call]");
  for (var i = 0; i < forms.length; i++) wire(forms[i]);
})();
