// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SphragisVault} from "../src/SphragisVault.sol";

/// The few Foundry cheatcodes these tests use (no forge-std: nothing is vendored).
interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function warp(uint256) external;
    function prank(address) external;
    function expectRevert(bytes calldata) external;
    function expectRevert() external;
    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    function readFile(string calldata) external view returns (string memory);
    function parseJsonKeys(string calldata, string calldata) external pure returns (string[] memory);
}

contract MockToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    uint8 public constant decimals = 18; // read by the watcher in node/chain/test/bridge-anvil.test.js

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) public virtual returns (bool) {
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += _afterFee(amount);
        return true;
    }

    function _afterFee(uint256 amount) internal virtual returns (uint256) {
        return amount;
    }
}

/// Burns 10% of every transfer.
contract FeeToken is MockToken {
    function _afterFee(uint256 amount) internal pure override returns (uint256) {
        return amount - amount / 10;
    }
}

/// Says false and moves nothing.
contract FalseToken is MockToken {
    function transferFrom(address, address, uint256) public pure override returns (bool) {
        return false;
    }
}

/// Deposits into the vault again from inside transferFrom.
contract ReentrantToken is MockToken {
    SphragisVault public vault;

    function setVault(SphragisVault v) external {
        vault = v;
        balanceOf[address(this)] = 1e30;
        allowance[address(this)][address(v)] = 1e30;
    }

    function transferFrom(address from, address to, uint256 amount) public override returns (bool) {
        if (from != address(this)) vault.deposit(amount, bytes32(uint256(1)));
        return super.transferFrom(from, to, amount);
    }
}

contract SphragisVaultTest {
    Vm constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    bytes32 constant DEPOSIT = keccak256("Deposit(address,bytes32,uint256)");
    uint256 constant MIN = 2e18;
    uint256 constant MAX = 40e18;
    uint256 constant DAILY = 60e18;
    uint256 constant CAP = 60e18;
    uint256 constant CLOSES = 30 days;
    bytes32 constant TO = 0x5a1e000000000000000000000000000000000000000000000000000000c0ffee;
    address constant ALICE = address(0xA11CE);

    MockToken token;
    SphragisVault vault;

    function setUp() public {
        token = new MockToken();
        vault = new SphragisVault(address(token), MIN, MAX, DAILY, CAP, CLOSES);
        vm.warp(10 days); // the start of a UTC day
        _fund(token, address(vault), 100e18);
    }

    function _fund(MockToken t, address v, uint256 amount) internal {
        t.mint(ALICE, amount);
        vm.prank(ALICE);
        t.approve(v, type(uint256).max);
    }

    function _err(string memory reason) internal pure returns (bytes memory) {
        return abi.encodeWithSignature("Error(string)", reason);
    }

    function _eq(uint256 a, uint256 b, string memory what) internal pure {
        require(a == b, what);
    }

    /// Deposits as ALICE and returns the one Deposit the call emitted, checking its topics.
    function _deposit(SphragisVault v, uint256 amount) internal returns (uint256 emitted) {
        vm.recordLogs();
        vm.prank(ALICE);
        v.deposit(amount, TO);
        Vm.Log[] memory logs = vm.getRecordedLogs();
        uint256 found;
        for (uint256 i; i < logs.length; i++) {
            if (logs[i].emitter != address(v)) continue;
            found++;
            require(logs[i].topics.length == 3, "topics");
            require(logs[i].topics[0] == DEPOSIT, "signature");
            require(logs[i].topics[1] == bytes32(uint256(uint160(ALICE))), "from");
            require(logs[i].topics[2] == TO, "to");
            emitted = abi.decode(logs[i].data, (uint256));
        }
        _eq(found, 1, "one Deposit");
    }

    function test_getters() public view {
        require(address(vault.token()) == address(token), "token");
        _eq(vault.minimum(), MIN, "minimum");
        _eq(vault.maximum(), MAX, "maximum");
        _eq(vault.daily(), DAILY, "daily");
        _eq(vault.cap(), CAP, "cap");
        _eq(vault.closes(), CLOSES, "closes");
    }

    function test_depositEmitsReceivedAmount() public {
        _eq(_deposit(vault, 3e18), 3e18, "emitted");
        _eq(token.balanceOf(address(vault)), 3e18, "vault balance");
        _eq(token.balanceOf(ALICE), 97e18, "alice balance");
        _eq(_deposit(vault, MIN), MIN, "exactly the minimum");
    }

    function test_feeOnTransferEmitsWhatArrived() public {
        FeeToken fee = new FeeToken();
        SphragisVault v = new SphragisVault(address(fee), MIN, MAX, DAILY, CAP, CLOSES);
        _fund(fee, address(v), 100e18);
        _eq(_deposit(v, 10e18), 9e18, "emitted after fee");
        _eq(fee.balanceOf(address(v)), 9e18, "vault balance");
        // 2.2 sent, 1.98 arrives: under the minimum
        vm.prank(ALICE);
        vm.expectRevert(_err("below minimum"));
        v.deposit(2.2e18, TO);
    }

    function test_falseReturnRefused() public {
        FalseToken f = new FalseToken();
        SphragisVault v = new SphragisVault(address(f), MIN, MAX, DAILY, CAP, CLOSES);
        _fund(f, address(v), 100e18);
        vm.prank(ALICE);
        vm.expectRevert(_err("transfer failed"));
        v.deposit(3e18, TO);
    }

    function test_revertingTransferRefused() public {
        vm.prank(address(0xB0B)); // no balance, no allowance
        vm.expectRevert();
        vault.deposit(3e18, TO);
    }

    function test_afterClosesRefused() public {
        vm.warp(CLOSES);
        _eq(_deposit(vault, MIN), MIN, "at closes");
        vm.warp(CLOSES + 1);
        vm.prank(ALICE);
        vm.expectRevert(_err("closed"));
        vault.deposit(MIN, TO);
    }

    function test_belowMinimumRefused() public {
        vm.prank(ALICE);
        vm.expectRevert(_err("below minimum"));
        vault.deposit(MIN - 1, TO);
    }

    function test_zeroAmountRefused() public {
        vm.prank(ALICE);
        vm.expectRevert(_err("below minimum"));
        vault.deposit(0, TO);
    }

    function _settingsRefused(address t, uint256 min, uint256 max, uint256 daily, uint256 cap, uint256 closes)
        internal
    {
        vm.expectRevert(_err("settings"));
        new SphragisVault(t, min, max, daily, cap, closes);
    }

    function test_badSettingsRefused() public {
        address t = address(token);
        _settingsRefused(address(0xdead), MIN, MAX, DAILY, CAP, CLOSES); // no contract at the token
        _settingsRefused(t, 0, MAX, DAILY, CAP, CLOSES); // no minimum
        _settingsRefused(t, MAX + 1, MAX, DAILY, CAP, CLOSES); // minimum over maximum
        _settingsRefused(t, MIN, DAILY + 1, DAILY, CAP, CLOSES); // maximum over daily
        _settingsRefused(t, MIN, MAX, CAP + 1, CAP, CLOSES); // daily over cap
        _settingsRefused(t, MIN, MAX, DAILY, CAP, block.timestamp); // closes not in the future
        // the edges themselves are allowed
        new SphragisVault(t, MAX, MAX, MAX, MAX, block.timestamp + 1);
    }

    function test_minimumUnderTheFeeRefused() public {
        // 18 decimals: 2e10 smallest units make 1 Sphragis unit, and the lowest release fee is 335,890 units
        uint256 atFee = 335_890 * 2e10;
        vm.expectRevert(_err("minimum under the fee"));
        new SphragisVault(address(token), atFee + 2e10 - 1, MAX, DAILY, CAP, CLOSES);
        new SphragisVault(address(token), atFee + 2e10, MAX, DAILY, CAP, CLOSES);
    }

    function test_dailyLimit() public {
        SphragisVault v = new SphragisVault(address(token), MIN, MAX, 50e18, 1000e18, CLOSES);
        _fund(token, address(v), 200e18);
        _deposit(v, 40e18);
        // 40 + 11 would pass 50 in the day; the refused deposit counts for nothing
        vm.prank(ALICE);
        vm.expectRevert(_err("over daily limit"));
        v.deposit(11e18, TO);
        vm.warp(11 days - 1); // the day's last second
        _eq(_deposit(v, 10e18), 10e18, "up to exactly the daily limit");
        vm.prank(ALICE);
        vm.expectRevert(_err("over daily limit"));
        v.deposit(MIN, TO);
        vm.warp(11 days); // the next UTC day starts empty
        _eq(_deposit(v, 40e18), 40e18, "the next day");
        _eq(_deposit(v, 10e18), 10e18, "the next day, to its limit");
    }

    function test_dailyLimitCountsWhatArrived() public {
        FeeToken fee = new FeeToken();
        SphragisVault v = new SphragisVault(address(fee), MIN, 20e18, 36e18, CAP, CLOSES);
        _fund(fee, address(v), 100e18);
        // 20 sent twice, 18 arrives twice: exactly the daily limit of 36
        _deposit(v, 20e18);
        _deposit(v, 20e18);
        vm.prank(ALICE);
        vm.expectRevert(_err("over daily limit"));
        v.deposit(MIN * 2, TO);
    }

    function test_zeroToRefused() public {
        vm.prank(ALICE);
        vm.expectRevert(_err("no address"));
        vault.deposit(MIN, bytes32(0));
    }

    function test_reentryRefused() public {
        ReentrantToken r = new ReentrantToken();
        SphragisVault v = new SphragisVault(address(r), MIN, MAX, DAILY, CAP, CLOSES);
        r.setVault(v);
        _fund(r, address(v), 100e18);
        vm.prank(ALICE);
        vm.expectRevert(_err("reentered"));
        v.deposit(3e18, TO);
    }

    function test_aboveMaximumRefused() public {
        _eq(_deposit(vault, MAX), MAX, "exactly the maximum");
        vm.prank(ALICE);
        vm.expectRevert(_err("above maximum"));
        vault.deposit(MAX + 1, TO);
    }

    function test_maximumHoldsForWhatArrived() public {
        FeeToken fee = new FeeToken();
        SphragisVault v = new SphragisVault(address(fee), MIN, MAX, DAILY, CAP, CLOSES);
        _fund(fee, address(v), 100e18);
        // 44 sent, 39.6 arrives: under the maximum
        _eq(_deposit(v, 44e18), 39.6e18, "emitted after fee");
        // 45 sent, 40.5 arrives: over it
        vm.prank(ALICE);
        vm.expectRevert(_err("above maximum"));
        v.deposit(45e18, TO);
    }

    function test_capHoldsForEverythingReceived() public {
        _deposit(vault, MAX);
        // 40 + 21 would pass the cap of 60; the refused deposit counts for nothing
        vm.prank(ALICE);
        vm.expectRevert(_err("over cap"));
        vault.deposit(CAP - MAX + 1, TO);
        _eq(_deposit(vault, CAP - MAX), CAP - MAX, "up to exactly the cap");
        _eq(token.balanceOf(address(vault)), CAP, "vault balance");
        vm.prank(ALICE);
        vm.expectRevert(_err("over cap"));
        vault.deposit(MIN, TO);
    }

    function test_capCountsWhatArrived() public {
        FeeToken fee = new FeeToken();
        SphragisVault v = new SphragisVault(address(fee), MIN, 20e18, 36e18, 36e18, CLOSES);
        _fund(fee, address(v), 100e18);
        // 20 sent twice, 18 arrives twice: exactly the cap of 36
        _deposit(v, 20e18);
        _deposit(v, 20e18);
        vm.prank(ALICE);
        vm.expectRevert(_err("over cap"));
        v.deposit(MIN * 2, TO);
    }

    /// The built ABI has deposit and the six getters, nothing else.
    function test_onlyDepositAndGetters() public view {
        string[] memory names =
            vm.parseJsonKeys(vm.readFile("out/SphragisVault.sol/SphragisVault.json"), "$.methodIdentifiers");
        _eq(names.length, 7, "seven functions");
        for (uint256 i; i < names.length; i++) {
            bytes32 n = keccak256(bytes(names[i]));
            require(
                n == keccak256("deposit(uint256,bytes32)") || n == keccak256("token()") || n == keccak256("minimum()")
                    || n == keccak256("maximum()") || n == keccak256("daily()") || n == keccak256("cap()")
                    || n == keccak256("closes()"),
                names[i]
            );
        }
    }

    /// No calldata, from anyone, with or without value, takes a token out.
    function testFuzz_nothingMovesTokensOut(address caller, bytes calldata data) public {
        _deposit(vault, 5e18);
        vm.prank(caller);
        (bool ok,) = address(vault).call(data);
        ok;
        require(token.balanceOf(address(vault)) >= 5e18, "balance fell");
        (bool paid,) = address(vault).call{value: 1}("");
        require(!paid, "took ether");
    }

    receive() external payable {}
}
