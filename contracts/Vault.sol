// SPDX-License-Identifier: MIT
pragma solidity ^0.8.20;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title  Share-based vault with deposit fee
/// @notice Configurable deposit fee (in bps), intended to be forwarded to a
///         treasury. Share price is derived from the vault's live `asset`
///         balance, so any tokens transferred in directly raise share value.
contract Vault {
    IERC20 public immutable asset;
    address public immutable treasury;
    uint256 public immutable feeBps;

    uint256 public totalShares;
    mapping(address => uint256) public balanceOf;

    event Deposit(address indexed user, uint256 assets, uint256 shares, uint256 fee);
    event Withdraw(address indexed user, uint256 assets, uint256 shares);
    event Transfer(address indexed from, address indexed to, uint256 shares);

    error ZeroAmount();
    error InsufficientShares();
    error ZeroAddress();
    error FeeTooHigh();

    constructor(IERC20 _asset, address _treasury, uint256 _feeBps) {
        if (_feeBps > 10_000) revert FeeTooHigh();
        asset = _asset;
        treasury = _treasury;
        feeBps = _feeBps;
    }

    function deposit(uint256 assets) external returns (uint256 shares) {
        if (assets == 0) revert ZeroAmount();

        uint256 fee = (assets * feeBps) / 10_000;
        uint256 net = assets - fee;

        uint256 balanceBefore = asset.balanceOf(address(this));
        shares = totalShares == 0
            ? net
            : (net * totalShares) / balanceBefore;
        if (shares == 0) revert ZeroAmount();

        asset.transferFrom(msg.sender, address(this), assets);

        totalShares += shares;
        balanceOf[msg.sender] += shares;
        emit Deposit(msg.sender, assets, shares, fee);
    }

    function withdraw(uint256 shares) external returns (uint256 assets) {
        if (shares == 0) revert ZeroAmount();
        if (balanceOf[msg.sender] < shares) revert InsufficientShares();

        uint256 balance = asset.balanceOf(address(this));
        assets = (shares * balance + totalShares - 1) / totalShares;

        balanceOf[msg.sender] -= shares;
        totalShares -= shares;
        asset.transfer(msg.sender, assets);
        emit Withdraw(msg.sender, assets, shares);
    }

    function transfer(address to, uint256 shares) external {
        if (to == address(0)) revert ZeroAddress();
        if (balanceOf[msg.sender] < shares) revert InsufficientShares();
        balanceOf[msg.sender] -= shares;
        balanceOf[to] += shares;
        emit Transfer(msg.sender, to, shares);
    }
}
