#!/usr/bin/env bash
# Run fixture checks by default. --diagnose [paths...] prints non-blocking style advice.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/../.."
node - "$@" <<'JS'
const assert = require('node:assert/strict');
const { processStr } = require('solhint');
const { readFileSync } = require('node:fs');
const { execFileSync } = require('node:child_process');
const parser = require('node:module').createRequire(require.resolve('solhint'))('@solidity-parser/parser');

// Solhint 6 reports ERROR=2 and WARN=3 in the JS API.
const error = 2, warn = 3;
const pragma = 'pragma solidity ^0.8.38;';
const contract = body => `${pragma} contract Probe { ${body} }`;
const named = 'import {A} from "./A.sol";';
const transfer = 'payable(msg.sender).transfer(1);';
const payment = body => contract(`uint256 public x; function pay() external { ${body} }`);
const probes = [
    ['duplicated-imports', error, `${pragma} ${named} ${named} contract Probe is A {}`, `${pragma} ${named} contract Probe is A {}`],
    ['no-global-import', error, `${pragma} import "./A.sol";`, `${pragma} ${named} contract Probe is A {}`],
    ['state-visibility', error, contract('uint256 x;'), contract('uint256 public x;')],
    ['visibility-modifier-order', error, contract('modifier ok(){_;} function f() ok external {}'),
        contract('modifier ok(){_;} function f() external ok {}')],
    ['avoid-tx-origin', warn, contract('function f() external view returns(address){return tx.origin;}'),
        contract('function f() external view returns(address){return msg.sender;}')],
    ['reentrancy', warn, payment(`${transfer} x = 1;`), payment(`x = 1; ${transfer}`)],
    ['gas-custom-errors', warn, contract('function f() external {revert("No");}'),
        contract('error Denied(); function f() external {revert Denied();}')],
    ['compiler-version', error, 'pragma solidity 0.7.0;', pragma],
    ['func-visibility', error, contract('function f() {}'), contract('constructor() {} function f() external {}')],
];
const scopes = [
    ['src/Probe.sol', require('./solhint.config'), []],
    ['test/Probe.t.sol', require('./solhint-test.config'), ['reentrancy', 'gas-custom-errors']],
    ['script/Probe.s.sol', require('./solhint-script.config'), ['no-global-import', 'gas-custom-errors']],
];
const ids = messages => messages.map(({ruleId, severity}) => [ruleId, severity]);
for (const [path, config, disabled] of scopes) {
    for (const [rule, severity, bad, good] of probes) {
        const lint = code => ids(processStr(code, config, path).messages);
        assert.deepEqual(lint(bad), disabled.includes(rule) ? [] : [[rule, severity]], `${path} ${rule} violation`);
        assert.deepEqual(lint(good), [], `${path} ${rule} control`);
    }
}

function advice(path, code) {
    if (/^src\/.*\.sol$/.test(path)) {
        return processStr(code, {rules: {ordering: 'warn'}}, path).messages;
    }
    assert.match(path, /^test\/.*\.t\.sol$/);
    const messages = [];
    function suggest(node, ruleId, message) {
        messages.push({line: node.loc.start.line, ruleId, severity: warn, message});
    }
    // Solhint's Foundry rule accepts testFoo and flags unrelated public helpers.
    parser.visit(parser.parse(code, {loc: true}), {
        FunctionDefinition(fn) {
            if (!['public', 'external'].includes(fn.visibility) || !/^(test|invariant)/.test(fn.name)) return;
            if (!/^(test(Fuzz)?|invariant)_[A-Za-z0-9]\w*$/.test(fn.name)) {
                suggest(fn, 'test-name', `Check ${fn.name} against test_, testFuzz_ or invariant_ naming`);
            }
            if (!fn.body) return;
            const inputs = fn.parameters.filter(p => /^u?int\d*$/.test(p.typeName.name)).map(p => p.name);
            parser.visit(fn.body, {
                FunctionCall(call) {
                    const callee = call.expression;
                    if (callee.memberName !== 'assume' || callee.expression?.name !== 'vm' || call.arguments.length !== 1) return;
                    const {operator, left, right} = call.arguments[0];
                    if (['<', '<=', '>', '>='].includes(operator) && left.type === 'Identifier' &&
                        inputs.includes(left.name) && right.type === 'NumberLiteral') {
                        suggest(call, 'prefer-bound', `Consider bound for ${left.name} instead of discarding inputs`);
                    }
                },
            });
        },
    });
    return messages;
}

const src = 'src/Probe.sol', test = 'test/Probe.t.sol';
assert.deepEqual(ids(advice(src, contract('function _f() private {} function g() external {}'))), [['ordering', warn]]);
assert.deepEqual(advice(src, contract('function g() external {} function _f() private {}')), []);
assert.deepEqual(ids(advice(test, contract('function testBad(uint256 x) public { vm.assume(x > 0); }'))),
    [['test-name', warn], ['prefer-bound', warn]]);
assert.deepEqual(advice(test, contract(`
    function configure() external {} function invariant_Safe() public {}
    function check_Property(uint256 x) external { vm.assume(x > 0); }
    function testFuzz_Valid(uint256 x) public {
        // vm.assume(x > 0);
        vm.assume(x != 1); vm.assume(x < limit / 2); x = bound(x, 1, 10);
    }`)), []);
console.log('Solhint scope and advisory probes passed');
const [mode, ...files] = process.argv.slice(2);
if (mode !== undefined) {
    assert.equal(mode, '--diagnose', 'Usage: test-prose-lint.sh [--diagnose [paths...]]');
    const paths = files.length ? files : execFileSync('git',
        ['ls-files', '-z', '--', 'src/*.sol', 'test/*.t.sol'], {encoding: 'utf8'}).split('\0').filter(Boolean);
    for (const path of paths) {
        for (const finding of advice(path, readFileSync(path, 'utf8'))) {
            assert.equal(finding.severity, warn, `${path}: ${finding.message}`);
            console.log(`${path}:${finding.line} [${finding.ruleId}] ${finding.message}`);
        }
    }
}
JS
