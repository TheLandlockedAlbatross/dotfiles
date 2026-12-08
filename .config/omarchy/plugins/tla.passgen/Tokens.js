.pragma library

// Split a passphrase into words and separators from passgen's word lengths, so
// a "none" separator still shows where one word ends and the next begins.
// Returns [{kind: "word"|"sep"|"none", text, index}].
function build(pass, lengths) {
  var out = []
  var pos = 0
  for (var i = 0; i < lengths.length; i++) {
    var len = Number(lengths[i])
    if (!(len > 0) || pos + len > pass.length) return [{ kind: "word", text: pass, index: 0 }]
    out.push({ kind: "word", text: pass.substr(pos, len), index: i })
    pos += len
    if (i < lengths.length - 1) {
      var ch = pass.charAt(pos)
      if (ch && !/[A-Za-z]/.test(ch)) { out.push({ kind: "sep", text: ch, index: i }); pos += 1 }
      else out.push({ kind: "none", text: "", index: i })
    }
  }
  if (pos < pass.length) out.push({ kind: "word", text: pass.substr(pos), index: lengths.length })
  return out
}
